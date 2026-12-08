import NowfrogCore
import SwiftUI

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
/// coordinates.
struct NowPlayingHost: View {
    let ui: MusicUI
    let presentation: PlayerPresentation
    var enterWorld: (() -> Void)?
    @State private var addBatch: TrackBatch?
    @State private var showQueue = false

    var body: some View {
        let p = presentation
        GeometryReader { g in
            let insets = g.safeAreaInsets
            ZStack(alignment: .topLeading) {
                NowPlayingSheet(ui: ui, presentation: p, insets: insets, window: CGSize(width: g.size.width + insets.leading + insets.trailing,
                                                                                       height: g.size.height + insets.top + insets.bottom),
                                openPage: openPage, addToPlaylist: { addBatch = TrackBatch(tracks: $0) }, showQueue: { showQueue = true })
                    .clipShape(RoundedRectangle(cornerRadius: p.sheetRadius, style: .continuous))
                    .offset(y: p.dragY)
                    .opacity(p.presence)
                if p.flying, let r = p.flyerRect, let track = ui.music.state.queue.current {
                    FlyingCover(url: track.artworkUrl, rect: r, radius: CoverFlight.lerp(p.mini?.radius ?? 8, Double(SFTheme.bigArtRadius), p.flight),
                                shadow: p.flight)
                        .opacity(p.flyerOpacity)
                }
            }
            .frame(width: g.size.width + insets.leading + insets.trailing, height: g.size.height + insets.top + insets.bottom, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .onAppear { p.didMount() }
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

/// The cover travelling between the mini player and Now Playing (radius lerped, shadow growing as it lands).
struct FlyingCover: View {
    let url: String?
    let rect: FlightRect
    let radius: Double
    let shadow: Double

    var body: some View {
        SFArtwork(url: url, size: CGFloat(max(rect.width, 1)), radius: CGFloat(radius))
            .frame(width: rect.width, height: rect.height)
            .shadow(color: .black.opacity(0.35 * min(1, max(0, shadow))), radius: 28, y: 18)
            .position(x: rect.midX, y: rect.midY)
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
    let openPage: (@escaping () -> Void) -> Void
    let addToPlaylist: ([Track]) -> Void
    let showQueue: () -> Void
    @Environment(\.musicEffects) private var effects
    @State private var swipeX: Double = 0
    @State private var swipeOpacity: Double = 1
    @State private var titleTop: Double = .nan
    @State private var guardBands: [String: CGRect] = [:]
    @State private var dragActive: Bool?

    private var music: MusicService { ui.music }
    private static let margin: CGFloat = 28
    /// SF coverSideFor: round(min(width − 56, height × 0.4)).
    private var side: CGFloat { (min(window.width - Self.margin * 2, window.height * 0.4)).rounded() }

    var body: some View {
        let state = music.state
        ZStack(alignment: .top) {
            SFTheme.nowPlayingBackground
            if let track = state.queue.current {
                if effects.fullCover {
                    FullCoverBackdrop(url: track.artworkUrl, titleTop: titleTop, swipeX: swipeX, swipeOpacity: swipeOpacity)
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
        .simultaneousGesture(dismissDrag)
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
            // without a source an empty line stays: the cover does not jump when it changes
            Text(PlayerProgress.nowPlayingSource(state.queue, SFText.translator)?.uppercased() ?? " ")
                .font(.system(size: 12, weight: .semibold)).tracking(0.3).foregroundStyle(SFTheme.playerSecondary)
                .lineLimit(1).multilineTextAlignment(.center)
                .padding(.top, 4).padding(.bottom, compact ? 8 : 16)
            artworkBox(track, playing: state.status == .playing)
            titleRow(track)
                .padding(.top, compact ? 16 : 24)
                .onGeometryChange(for: Double.self) { $0.frame(in: .named("sheet")).minY } action: { titleTop = $0 }
            Scrubber(music: music).id(track.id).padding(.top, compact ? 10 : 14)
            transport(state).padding(.top, compact ? 8 : 14)
            if state.status == .error, let message = state.errorMessage { errorRow(message).padding(.top, 10) }
            volumeRow.padding(.top, compact ? 10 : 18)
            Spacer(minLength: 12)
            bottomRow
        }
    }

    // MARK: artwork

    private func artworkBox(_ track: Track, playing: Bool) -> some View {
        GeometryReader { g in
            let s = max(0, min(side, g.size.width, g.size.height))
            CoverSwipeView(x: $swipeX, opacity: $swipeOpacity, width: window.width,
                           onSkip: { dir in dir > 0 ? music.next() : music.previous() }) {
                ScalingArtwork(url: track.artworkUrl, side: s, playing: playing)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                        // resting frame only: not while dragged down or swiped sideways
                        if presentation.dragY == 0, swipeX == 0 { presentation.coverLaidOut(rect) }
                    }
                    .opacity(effects.fullCover || presentation.flying ? 0 : 1)
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .frame(minHeight: 120, maxHeight: side)
        .layoutPriority(1)
    }

    // MARK: title row

    private func titleRow(_ track: Track) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text(track.title).font(.system(size: 22, weight: .semibold)).tracking(-0.3).foregroundStyle(.white).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Button {
                    guard track.artistId != nil else { return }
                    openPage { ui.goToArtist(track) }
                } label: {
                    Text(track.artists.joined(separator: ", ")).font(.system(size: 22)).tracking(-0.3)
                        .foregroundStyle(SFTheme.playerSecondary).lineLimit(1)
                }
                .buttonStyle(PressOpacityStyle(pressed: 0.5))
                .disabled(track.artistId == nil)
                .accessibilityHint(track.artistId != nil ? SFText.t("player.openArtistHint") : "")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            let liked = ui.isLiked(track)
            HStack(spacing: 0) {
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
            .glassEffect(effects.glassInteractive ? .regular.interactive() : .regular, in: Capsule())
        }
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
                Text(SFText.t("common.retry")).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 22).padding(.vertical, 9)
            }
            .buttonStyle(.plain)
            .glassEffect(effects.glassInteractive ? .regular.tint(SFTheme.darkAccent).interactive() : .regular.tint(SFTheme.darkAccent), in: Capsule())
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
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("sheet")) } action: { guardBands["volume"] = $0 }
    }

    private var bottomRow: some View {
        HStack(spacing: 0) {
            // Lyrics arrive with their own phase; the slot stays so AirPlay keeps its place.
            Color.clear.frame(maxWidth: .infinity).frame(height: 44)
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

    // MARK: swipe to dismiss

    /// Pan down (activeOffsetY 12, failOffsetX ±20); touches starting on a guard band (volume) never dismiss.
    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .named("sheet"))
            .onChanged { v in
                if dragActive == nil {
                    let start = v.startLocation
                    let guarded = guardBands.values.contains { $0.insetBy(dx: -6, dy: -6).contains(start) }
                    dragActive = !guarded && v.translation.height > 0 && abs(v.translation.width) < 20 && abs(v.translation.height) > abs(v.translation.width)
                }
                if dragActive == true { presentation.dragChanged(v.translation.height) }
            }
            .onEnded { v in
                defer { dragActive = nil }
                guard dragActive == true else { return }
                presentation.dragEnded(v.translation.height, velocity: v.velocity.height)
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
    @Environment(\.musicTransitions) private var transitions

    var body: some View {
        SFArtwork(url: url, size: side, radius: SFTheme.bigArtRadius)
            .background(RoundedRectangle(cornerRadius: SFTheme.bigArtRadius, style: .continuous).fill(SFTheme.nowPlayingBackground)
                .shadow(color: .black.opacity(0.35), radius: 28, y: 18))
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
            .gesture(DragGesture(minimumDistance: 12)
                .onChanged { v in
                    if horizontal == nil { horizontal = abs(v.translation.width) > abs(v.translation.height) }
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
