import NowfrogCore
import SwiftUI

/// Year in review as stories (SF `app/wrapped.tsx`, mockup Wrapped.dc.html), full screen and always dark. Opened from
/// the Profile card (the window's year: December – 15 January) or from Settings › Wrapped preview (the current year,
/// always); outside the window without preview it closes at once. The logic is in `RecapSession`, the cards in the
/// Recap*Card files.
struct WrappedScreen: View {
    let ui: MusicUI
    let preview: Bool
    @State private var session: RecapSession
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    init(ui: MusicUI, preview: Bool) {
        self.ui = ui
        self.preview = preview
        _session = State(initialValue: RecapSession(ui: ui, preview: preview))
    }

    var body: some View {
        GeometryReader { geo in
            let insets = geo.safeAreaInsets
            let window = CGSize(width: geo.size.width + insets.leading + insets.trailing,
                                height: geo.size.height + insets.top + insets.bottom)
            if let year = session.year {
                RecapStage(session: session, year: year, window: window)
            }
        }
        .background(RecapStyle.mockupBase.ignoresSafeArea())
        // the cover hides the world's toast host: notices (playlist created) show here
        .toastHost(ui.toast)
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .wrappedMusic(session.previews, track: session.musicTrack, active: session.musicActive)
        .onAppear {
            session.setScene(phase)
            session.setScreenReader(voiceOver)
            session.start()
        }
        .onDisappear { session.stop() }
        .onChange(of: phase) { _, new in session.setScene(new) }
        .onChange(of: voiceOver) { _, on in session.setScreenReader(on) }
    }
}

/// Backdrop, tap layer, bars, eyebrow, close button, the card, the paused badge.
private struct RecapStage: View {
    let session: RecapSession
    let year: Int
    let window: CGSize

    var body: some View {
        ZStack {
            RecapBackdrop(kind: session.empty || session.failed ? .intro : session.kind)
            if session.showStory {
                RecapTouchLayer(session: session, width: window.width)
            }
            VStack(spacing: 0) {
                bars
                header
                    .padding(.top, 12)
                stage
                    .padding(.top, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, RecapStyle.margin)
            .padding(.top, 10)
            .padding(.bottom, 14)
            if session.suspended && session.showStory {
                RecapPausedBadge()
            }
        }
    }

    private var bars: some View {
        ZStack {
            if session.showStory {
                StoryBars(count: session.cards.count, index: session.index, progress: session.progress)
            }
        }
        .frame(height: 3)
        .allowsHitTesting(false)
    }

    private var header: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .leading) {
                if session.showStory && session.kind != .intro {
                    Text(SFText.t("wrapped.eyebrow", ["year": .string(RecapText.year(year))]))
                        .font(.sf(15, weight: .bold))
                        .tracking(1.2)
                        .textCase(.uppercase)
                        .foregroundStyle(RecapStyle.soft)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .allowsHitTesting(false)
            GlassCircleButton(symbol: "xmark", label: SFText.t("common.close")) { session.leave() }
        }
    }

    @ViewBuilder private var stage: some View {
        ZStack {
            if session.empty {
                RecapMessageCard(symbol: "music.note", text: SFText.t("wrapped.empty")) { session.leave() }
            } else if session.failed {
                RecapMessageCard(symbol: "exclamationmark.triangle", text: SFText.t("wrapped.error")) { session.leave() }
            } else {
                // cards crossfade (opacity only, also with Reduce Motion)
                RecapStoryCard(kind: session.kind, year: year, session: session, window: window)
                    .id(session.kind)
                    .transition(.asymmetric(insertion: .opacity.animation(.easeInOut(duration: 0.26)),
                                            removal: .opacity.animation(.easeInOut(duration: 0.18))))
            }
        }
    }
}

/// The layer of the taps (forward, back, pause), under the cards whose buttons stay outside it. For VoiceOver an
/// adjustable element: swipe up or down to change story.
private struct RecapTouchLayer: View {
    let session: RecapSession
    let width: CGFloat
    @State private var pressing = false
    /// Resets by itself when the system cancels the touch (onEnded is not called then): the press still ends.
    @GestureState private var touching = false

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .ignoresSafeArea()
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($touching) { _, state, _ in state = true }
                    .onChanged { value in
                        guard !pressing else { return }
                        pressing = true
                        session.pressBegan(left: value.startLocation.x < width / 3)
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
            .accessibilityElement()
            .accessibilityLabel(SFText.t("wrapped.a11y.label"))
            .accessibilityValue(session.storyText(session.index))
            .accessibilityHint(SFText.t("wrapped.a11y.hint"))
            .accessibilityAdjustableAction { direction in
                session.step(direction == .increment ? .right : .left)
            }
    }
}

/// Badge in the middle after the background or an interruption: the story restarts with a tap.
private struct RecapPausedBadge: View {
    @State private var shown = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "play.fill")
                .font(.system(size: 22))
            Text(SFText.t("wrapped.paused"))
                .font(.sf(16, weight: .bold))
        }
        .foregroundStyle(RecapStyle.text)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .opacity(shown ? 1 : 0)
        .onAppear { withAnimation(.easeInOut(duration: 0.26)) { shown = true } }
        .allowsHitTesting(false)
    }
}

/// Empty year or read error: a kind message and Close.
private struct RecapMessageCard: View {
    let symbol: String
    let text: String
    let onClose: () -> Void
    @State private var shown = false

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: symbol)
                .font(.system(size: 44))
                .foregroundStyle(RecapStyle.text)
            Text(text)
                .font(.sf(20, weight: .bold))
                .foregroundStyle(RecapStyle.text)
                .multilineTextAlignment(.center)
            Button(action: onClose) {
                Text(SFText.t("common.close"))
                    .font(.sf(16, weight: .heavy))
                    .foregroundStyle(RecapStyle.mockupBase)
                    .padding(.horizontal, 28)
                    .frame(minWidth: 160)
                    .frame(height: 50)
                    .background(Color.white, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(PressOpacityStyle())
            .padding(.top, 6)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(shown ? 1 : 0)
        .onAppear { withAnimation(.easeInOut(duration: 0.26)) { shown = true } }
    }
}
