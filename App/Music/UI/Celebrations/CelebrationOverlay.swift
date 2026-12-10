import Combine
import NowfrogCore
import SwiftUI
import UIKit

/// Milestone celebration (SF `ui/CelebrationOverlay.tsx`): full screen over the Spotifrog world, aurora of the
/// milestone's colours, confetti and the milestone in big («100 hours of music!»). It closes with a tap or by itself
/// after 4 s (with VoiceOver on only with a tap: there is time to listen); several milestones one after the other
/// (`CelebrationQueue`), and for each one taps in the first 450 ms are ignored (a double tap does not skip the next).
/// With fade transitions (Reduce Motion or Low Power Mode) no confetti nor movement: fades only.
///
/// Only over the tabs: with a modal of the world open (Wrapped, Now Playing, Settings, Add to playlist, first launch)
/// the celebration waits (`blocked`), as it does with the keyboard up and the app not active. The 4 s timer starts
/// only when the milestone is on screen and starts over at every appearance. nowfrog: the milestone notification stays
/// in Notification Center (the celebration does not replace it), and «All milestones» opens the history.
struct CelebrationOverlay: View {
    let queue: CelebrationQueue
    /// A modal of the world is open: the celebration waits for the tabs.
    let blocked: Bool
    /// nowfrog: opens the Milestones page (history and what is next) from the celebration.
    var openHistory: (() -> Void)?
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var keyboard = false

    var body: some View {
        let open = phase == .active && !blocked && !keyboard
        let current = open ? queue.current : nil
        ZStack {
            if let current {
                // the container fades in and out; between two milestones the content is rebuilt (its own entrances)
                ZStack {
                    CelebrationMilestoneView(queue: queue, milestone: current, more: queue.moreCount, autoClose: !voiceOver,
                                             openHistory: openHistory)
                        .id(current.key)
                }
                .accessibilityAddTraits(.isModal)
                .transition(.asymmetric(insertion: AnyTransition.opacity.animation(.easeInOut(duration: 0.26)),
                                        removal: AnyTransition.opacity.animation(.easeInOut(duration: 0.22))))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in keyboard = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in keyboard = false }
    }
}

/// One milestone. Rebuilt for every milestone and every time the celebration becomes visible again: the auto close
/// timer starts on appearance and starts over at every appearance.
private struct CelebrationMilestoneView: View {
    let queue: CelebrationQueue
    let milestone: Milestone
    let more: Int
    let autoClose: Bool
    var openHistory: (() -> Void)?
    @Environment(\.musicEffects) private var effects
    @State private var tapGuard = TapGuard(intervalMs: Int64(Celebrations.tapGuardMs))
    @State private var badgeIn = false
    @State private var textsIn = false

    private static let soft = Color.white.opacity(0.72)
    /// Dark base with the aurora off (like Stats and Wrapped).
    private static let darkBase = Color(hex: 0x0B0B0F)
    /// Veil over the aurora, for the text's readability.
    private static let scrim = Color.black.opacity(0.28)
    /// The big badge: the kind's medal, as on the Profile board.
    private static let badge: CGFloat = 148

    var body: some View {
        let colors = Celebrations.celebrationColors(milestone.kind)
        // big text with the special kinds' emoji; label and VoiceOver announcement without (it would read its name)
        let texts = Celebrations.celebrationTexts(milestone, more: more, translator: SFText.translator)
        let key = milestone.key
        let fade = effects.transitions == .fade
        let dismiss = SFText.t("stats.celebration.dismiss")
        ZStack {
            backdrop(colors.aurora)
            if !fade {
                CelebrationConfetti(hexColors: colors.confetti, seed: milestone.value)
            }
            VStack(spacing: 0) {
                badgeView(fade: fade)
                textsView(texts)
                    .padding(.top, 28)
                    .opacity(textsIn ? 1 : 0)
            }
            .padding(.horizontal, 32)
            .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 18) {
                if let openHistory {
                    // nowfrog: the history of every milestone and what is next
                    Button {
                        queue.done(key)
                        openHistory()
                    } label: {
                        Text(SFText.t("milestones.all"))
                            .font(.sf(15, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .glassEffect(.regular, in: Capsule())
                    }
                    .buttonStyle(PressOpacityStyle(pressed: 0.5))
                    .opacity(textsIn ? 1 : 0)
                }
                Text(dismiss)
                    .font(.sf(14))
                    .foregroundStyle(Self.soft)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .allowsHitTesting(false)
            }
            .padding(.bottom, 56)
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture {
            if tapGuard.accept(Self.nowMs) { queue.done(key) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(texts.label)
        .accessibilityHint(dismiss)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { queue.done(key) }
        .accessibilityAction(named: SFText.t("milestones.all")) {
            queue.done(key)
            openHistory?()
        }
        .onAppear {
            // the appearance counts as an accepted tap: taps in the first Celebrations.tapGuardMs are dropped
            _ = tapGuard.accept(Self.nowMs)
            AccessibilityNotification.Announcement(texts.label).post()
            let badgeAnimation: Animation = fade
                ? .easeInOut(duration: 0.32)
                : .interpolatingSpring(mass: 1, stiffness: 150, damping: 11).delay(0.12)
            withAnimation(badgeAnimation) { badgeIn = true }
            withAnimation(.easeInOut(duration: 0.32).delay(fade ? 0 : 0.26)) { textsIn = true }
        }
        .task(id: autoClose) {
            guard autoClose else { return }
            try? await Task.sleep(for: .milliseconds(Celebrations.autoCloseMs))
            guard !Task.isCancelled else { return }
            queue.done(key)
        }
    }

    private static var nowMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    @ViewBuilder private func backdrop(_ aurora: [String]) -> some View {
        if effects.auroraVisible {
            ZStack {
                AuroraView(colors: aurora, speed: auroraSpeed(effects.intensity), paused: !effects.auroraAnimated)
                Self.scrim
            }
        } else {
            Self.darkBase
        }
    }

    /// The kind's medal (gradient of its two colours, white symbol: readable on every aurora), with the spring or
    /// fading in.
    private func badgeView(fade: Bool) -> some View {
        ZStack {
            MedalFace(kind: milestone.kind, glow: 32)
            Image(systemName: MilestoneMedal.symbol(milestone.kind))
                .resizable()
                .scaledToFit()
                .fontWeight(.semibold)
                .foregroundStyle(.white)
                .frame(width: 64, height: 64)
        }
        .frame(width: Self.badge, height: Self.badge)
        .scaleEffect(fade || badgeIn ? 1 : 0.001)
        .opacity(!fade || badgeIn ? 1 : 0)
    }

    private func textsView(_ texts: CelebrationTexts) -> some View {
        VStack(spacing: 0) {
            Text(SFText.t("stats.celebration.title").uppercased())
                .font(.sf(15, weight: .bold))
                .tracking(1.2)
                .foregroundStyle(Self.soft)
            Text(texts.text)
                .font(.sf(38, weight: .heavy))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.5)
                .padding(.top, 8)
            if let moreText = texts.more {
                Text(moreText)
                    .font(.sf(17, weight: .semibold))
                    .foregroundStyle(Self.soft)
                    .padding(.top, 10)
            }
        }
    }
}

/// Confetti (SF `Confetti`/`Piece`): one 0 → 1 progress over 3.4 s moves every particle; drawn in a Canvas. Each
/// piece falls speeding up a little, sways and spins, and flips showing its edge (paper effect); before its start and
/// at the end it is not drawn.
private struct CelebrationConfetti: View {
    private let colors: [Color]
    private let particles: [ConfettiParticle]
    @State private var start = Date()
    @State private var finished = false

    /// Particles: enough for the party, few for the frame budget.
    private static let count = 40
    /// Duration of the fall.
    private static let durationMs = 3400

    init(hexColors: [String], seed: Int) {
        colors = hexColors.map { Color(hexString: $0) }
        particles = Celebrations.confettiParticles(count: Self.count, colors: hexColors.count, seed: UInt32(truncatingIfNeeded: seed))
    }

    var body: some View {
        let start = self.start
        TimelineView(.animation(paused: finished)) { context in
            Canvas { gc, size in
                let elapsed = context.date.timeIntervalSince(start) * 1000
                let progress = min(1, max(0, elapsed / Double(Self.durationMs)))
                for p in particles {
                    draw(p, progress: progress, in: gc, size: size)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .task {
            try? await Task.sleep(for: .milliseconds(Self.durationMs))
            finished = true
        }
    }

    private func draw(_ p: ConfettiParticle, progress: Double, in gc: GraphicsContext, size: CGSize) {
        let f = min(1, max(0, (progress - p.delay) / p.fall))
        guard f > 0, f < 1, !colors.isEmpty else { return }
        let y = -32 + (size.height + 64) * (f * (0.55 + 0.45 * f))
        let x = p.x * size.width + p.drift * sin(f * Double.pi * 3)
        let flip = cos(f * Double.pi * 4 * abs(p.spin))
        var piece = gc
        // RN transforms turn around the view's centre
        piece.translateBy(x: x + p.width / 2, y: y + p.height / 2)
        piece.rotate(by: .degrees(p.spin * 360 * f))
        piece.scaleBy(x: 1, y: flip)
        let rect = CGRect(x: -p.width / 2, y: -p.height / 2, width: p.width, height: p.height)
        piece.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(colors[p.color % colors.count]))
    }
}
