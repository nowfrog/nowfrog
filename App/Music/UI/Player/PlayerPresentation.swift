import NowfrogCore
import SwiftUI
import UIKit

/// How Now Playing opens and closes (SF `player.tsx` PlayerTransitionProvider, `state/playerTransition.ts`): the cover
/// flies from the mini player's artwork (`flight`), the screen slides up (`slide`: swipe-up open, full cover, unusable
/// mini rect) or only fades (`fade`: Reduce Motion, Low Power). One per host (root tab bar, Music world), drawn as an
/// overlay above its TabView so the cover can cross from the tab bar accessory into the player.
@MainActor
@Observable
final class PlayerPresentation {
    // SF timings (player.tsx:160-200)
    static let presenceIn = Animation.timingCurve(0.25, 0.46, 0.45, 0.94, duration: 0.32)   // ease-out quad
    static let presenceOut = Animation.timingCurve(0.25, 0.46, 0.45, 0.94, duration: 0.26)
    static let flightDuration = 0.38, flightBounce = 0.12                                    // {380 ms, ratio 0.88}
    static let enterTimeout: Duration = .milliseconds(500)
    static let giveUp: Duration = .milliseconds(2500)
    static let dismissDistance = 140.0, dismissVelocity = 1000.0
    static let backSpring = Animation.interpolatingSpring(mass: 1, stiffness: 260, damping: 22)
    static let dragCornerRadius = 44.0

    private(set) var isOpen = false
    private(set) var passage: PlayerPassage = .slide
    /// Mini artwork when the flight started (window coordinates).
    private(set) var mini: MiniArtwork?
    /// Resting big cover (window coordinates, dragY 0), from the player's layout.
    private(set) var cover: FlightRect?
    /// 0 at the mini artwork, 1 at the big cover. The flyer stays mounted while open with the flight passage and
    /// animates this value itself (FlyingCover is Animatable), so a close mid-flight starts from where it is.
    private(set) var flight: Double = 0
    /// The flyer is visible (entrance or close in progress).
    private(set) var flying = false
    private(set) var flyerOpacity: Double = 1
    /// Backdrop and controls.
    private(set) var presence: Double = 0
    /// Sheet offset (slide passage, swipe to dismiss).
    var dragY: Double = 0
    private(set) var window = WindowSize(width: 390, height: 844)
    /// Safe area of the window, read from UIKit (the overlay ignores the safe area).
    private(set) var insets = EdgeInsets()
    private(set) var closing = false
    /// Current transitions, kept up to date by the host: closing fades if they became `fade` while open.
    var transitions: Transitions = .full
    /// Full-screen cover (Settings › Appearance) as Now Playing draws it, kept up to date by the host: with it on there
    /// is no small cover to fly, so the sheet slides in and out and the cover keeps its size.
    var fullCover = false
    /// The mini artwork is hidden while its cover is flying or shown in Now Playing.
    var hidesMiniArtwork: Bool { isOpen && passage == .flight }

    @ObservationIgnored weak var miniProbe: FrameProbeView?
    @ObservationIgnored var miniRadius: Double = 8
    @ObservationIgnored private var tapGuard = TapGuard()
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var pendingVelocity: Double = 0
    @ObservationIgnored private var mounted = false
    @ObservationIgnored private var closeThen: (() -> Void)?

    private var nowMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    /// Opens Now Playing. `slide`: swipe-up open (no flight); `velocity`: finger vy in pt/s (negative = up).
    func open(slide: Bool = false, velocity: Double = 0, transitions: Transitions, fullCover: Bool) {
        guard !isOpen, tapGuard.accept(nowMs) else { return }
        if let w = miniProbe?.window ?? UIApplication.shared.keyWindowRef {
            window = WindowSize(width: w.bounds.width, height: w.bounds.height)
            let i = w.safeAreaInsets
            insets = EdgeInsets(top: i.top, leading: i.left, bottom: i.bottom, trailing: i.right)
        }
        self.transitions = transitions
        mini = slide || fullCover ? nil : miniProbe?.windowFrame.map {
            MiniArtwork(rect: FlightRect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height), radius: miniRadius)
        }
        passage = CoverFlight.playerPassage(transitions, mini, window)
        generation += 1
        mounted = false
        closing = false
        cover = nil
        flight = 0
        flyerOpacity = 1
        pendingVelocity = velocity
        flying = passage == .flight
        presence = passage == .slide ? 1 : 0
        dragY = passage == .slide ? window.height : 0
        isOpen = true
    }

    /// The overlay is on screen: start the entrance (animating from here, not from the same transaction as the
    /// insertion).
    func didMount(fullCover: Bool) {
        guard isOpen, !mounted else { return }
        mounted = true
        self.fullCover = fullCover
        let entrance = CoverFlight.entrancePassage(opened: passage, fullCover: fullCover)
        if entrance != passage {
            // opened for a flight, but the cover is full screen: the sheet slides up from below instead, animated
            // on the next turn so it starts from the committed position off screen
            passage = entrance
            mini = nil
            flying = false
            presence = 1
            dragY = window.height
            let gen = generation
            Task { [weak self] in
                guard let self, gen == self.generation, self.isOpen, !self.closing else { return }
                self.enter()
            }
            return
        }
        enter()
    }

    private func enter() {
        let gen = generation
        switch passage {
        case .slide:
            let rel = max(0, -pendingVelocity) / max(1, window.height)
            withAnimation(.interpolatingSpring(duration: 0.42, bounce: 0, initialVelocity: rel)) { dragY = 0 }
        case .fade:
            withAnimation(Self.presenceIn) { presence = 1 }
        case .flight:
            withAnimation(Self.presenceIn) { presence = 1 }
            if cover != nil { fly() } else {
                Task { [weak self] in
                    // cover not laid out: the flyer holds at the mini artwork, then gives up and fades out
                    try? await Task.sleep(for: Self.giveUp)
                    guard let self, gen == self.generation, self.cover == nil, self.flying else { return }
                    withAnimation(.linear(duration: 0.15), completionCriteria: .removed) { self.flyerOpacity = 0 } completion: {
                        if gen == self.generation { self.flying = false }
                    }
                }
            }
        }
    }

    /// The big cover's resting frame (window coordinates).
    func coverLaidOut(_ rect: CGRect) {
        guard rect.width > 0, rect.height > 0 else { return }
        let r = FlightRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
        guard r != cover else { return }
        let first = cover == nil
        cover = r
        if flying, !closing, flight == 0, first, mounted { fly() }
    }

    private func fly() {
        guard let cover, let mini else { return }
        let gen = generation
        let v = CoverFlight.flightVelocity(pendingVelocity, mini.rect.midY, cover.midY)
        withAnimation(.interpolatingSpring(duration: Self.flightDuration, bounce: Self.flightBounce, initialVelocity: v),
                      completionCriteria: .removed) { flight = 1 } completion: { [weak self] in
            guard let self, gen == self.generation, !self.closing else { return }
            self.flying = false
        }
    }

    /// Closes Now Playing (`velocity`: finger vy, pt/s, positive = down); `then` runs after the animation, e.g. to
    /// open an artist page (SF useOpenMediaPage).
    func close(velocity: Double = 0, then: (() -> Void)? = nil) {
        guard isOpen else { then?(); return }
        if closing { if let then { let prior = closeThen; closeThen = { prior?(); then() } }; return }
        closing = true
        closeThen = then
        generation += 1
        let gen = generation
        let done: () -> Void = { [weak self] in self?.finish(gen) }
        switch CoverFlight.closePassage(transitions, opened: passage, fullCover: fullCover) {
        case .flight where mini != nil && cover != nil:
            // the flyer is mounted at `flight` (1 at rest, in between mid-entrance): show it and spring back to 0
            // from there, towards the mini artwork measured at open (SF reuses that rect)
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { flyerOpacity = 1; flying = true }
            let from = CoverFlight.flyerRect(mini: mini!.rect, cover: cover, dragY: dragY, t: 1)
            let v = CoverFlight.flightVelocity(velocity, from.midY, mini!.rect.midY)
            withAnimation(Self.presenceOut) { presence = 0 }
            withAnimation(.interpolatingSpring(duration: Self.flightDuration, bounce: Self.flightBounce, initialVelocity: v),
                          completionCriteria: .removed) { flight = 0 } completion: { done() }
        case .slide:
            let rel = max(0, velocity) / max(1, window.height - dragY)
            withAnimation(.interpolatingSpring(duration: 0.32, bounce: 0, initialVelocity: rel), completionCriteria: .logicallyComplete) {
                dragY = window.height
            } completion: { done() }
        default:
            // fade (also a flight whose cover never laid out): the flyer, if still visible, fades with the rest
            withAnimation(Self.presenceOut, completionCriteria: .removed) { presence = 0; flyerOpacity = 0 } completion: { done() }
        }
    }

    private func finish(_ gen: Int) {
        guard gen == generation else { return }
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            isOpen = false
            flying = false
            closing = false
            presence = 0
            dragY = 0
            flight = 0
            cover = nil
            flyerOpacity = 1
        }
        let then = closeThen
        closeThen = nil
        if let then { Task { @MainActor in then() } }
    }

    // MARK: swipe to dismiss

    func dragChanged(_ dy: Double) {
        guard !closing else { return }
        // follows the finger 1:1: never animated, and a spring still running (entrance, spring back) stops here
        var t = Transaction(animation: nil)
        t.disablesAnimations = true
        withTransaction(t) { dragY = max(0, dy) }
    }

    func dragEnded(_ dy: Double, velocity vy: Double) {
        guard !closing else { return }
        if dy > Self.dismissDistance || vy > Self.dismissVelocity {
            close(velocity: vy)
        } else {
            withAnimation(Self.backSpring) { dragY = 0 }
        }
    }

    /// Corner radius while dragging: 0 → 44 as dragY goes 0 → 80.
    var sheetRadius: Double { min(1, max(0, dragY / 80)) * Self.dragCornerRadius }
}

/// A UIKit probe for a view's frame in window coordinates: the tab bar accessory lives in its own hosting hierarchy,
/// so SwiftUI's global space is not the window there (SF `measureInWindow`).
final class FrameProbeView: UIView {
    var windowFrame: CGRect? {
        guard window != nil, bounds.width > 0 else { return nil }
        return convert(bounds, to: nil)
    }
}

struct FrameProbe: UIViewRepresentable {
    let attach: (FrameProbeView) -> Void

    func makeUIView(context: Context) -> FrameProbeView {
        let v = FrameProbeView()
        v.isUserInteractionEnabled = false
        v.backgroundColor = .clear
        attach(v)
        return v
    }

    func updateUIView(_ view: FrameProbeView, context: Context) { attach(view) }
}

extension UIApplication {
    var keyWindowRef: UIWindow? {
        connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    }
}

private struct PlayerPresentationKey: EnvironmentKey {
    static let defaultValue: PlayerPresentation? = nil
}

extension EnvironmentValues {
    /// Now Playing of the current host (root tab bar or Music world).
    var playerPresentation: PlayerPresentation? {
        get { self[PlayerPresentationKey.self] }
        set { self[PlayerPresentationKey.self] = newValue }
    }
}
