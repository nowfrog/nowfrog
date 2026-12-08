import NowfrogCore
import SwiftUI

/// Now Playing progress bar like Apple Music (SF `player.tsx` Scrubber): 5 pt track without a thumb, 10 pt and 3 %
/// wider under the finger with a spring, dragged from anywhere (relative), rubber band beyond the edges; while
/// dragging the times show the finger's value; after release the bar holds it until the engine caught up. Adjustable
/// for VoiceOver (±10 s).
struct Scrubber: View {
    let music: MusicService
    var compact = false
    @State private var scrub = Scrub.State()
    /// Shown fraction outside a drag (animated linearly between ticks).
    @State private var progress: Double = 0
    @State private var lastSec: Double = 0
    @State private var dragStart: Double?
    @State private var dragFraction: Double = 0
    @State private var pressed = false
    @State private var thick: Double = 0
    @State private var overshoot: Double = 0
    @State private var width: Double = 0
    @State private var settle: Task<Void, Never>?
    @Environment(\.musicTransitions) private var transitions

    private static let spring = Animation.interpolatingSpring(mass: 0.6, stiffness: 260, damping: 15)
    private static let tick = Animation.linear(duration: 0.5)

    private var duration: Double {
        if let d = music.state.queue.current?.durationSec, d > 0 { return Double(d) }
        return music.duration
    }
    private var known: Bool { duration > 0 }
    private func clamp(_ v: Double) -> Double { known ? min(max(v, 0), duration) : 0 }
    private var shown: Double { scrub.shown(position: music.position) }
    private var fraction: Double { known ? clamp(shown) / duration : 0 }

    var body: some View {
        let g = Scrub.track(thick: thick, overshoot: overshoot, width: width)
        let fill = dragStart != nil ? dragFraction : progress
        VStack(spacing: 0) {
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.25))
                Rectangle().fill(Color.white).frame(width: max(0, min(1, fill)) * width).opacity(g.fillOpacity)
            }
            .frame(height: g.height)
            .clipShape(Capsule())
            .scaleEffect(x: g.scaleX, y: 1)
            .offset(x: g.translateX)
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .contentShape(Rectangle())
            .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
            .gesture(drag)
            .accessibilityElement()
            .accessibilityLabel(SFText.t("player.position"))
            .accessibilityValue(known ? SFText.t("player.positionValue", ["elapsed": .string(elapsed), "total": .string(PlayerProgress.formatClock(duration))]) : elapsed)
            .accessibilityAdjustableAction { dir in
                guard known else { return }
                seek(Scrub.voiceOverTarget(shown: shown, step: dir == .increment ? 1 : -1, duration: duration))
            }
            HStack {
                Text(elapsed)
                Spacer()
                Text(PlayerProgress.formatRemaining(shown, duration))
            }
            .font(.system(size: 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(SFTheme.playerTertiary)
            .accessibilityHidden(true)
        }
        .onAppear { progress = fraction; lastSec = shown }
        .onChange(of: fraction) { _, f in
            guard dragStart == nil else { return }
            let now = shown
            if Scrub.animatesTick(from: lastSec, to: now, playing: music.state.status == .playing, interacting: scrub.interacting) {
                withAnimation(Self.tick) { progress = f }
            } else {
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { progress = f }
            }
            lastSec = now
        }
        .onDisappear { settle?.cancel() }
    }

    private var elapsed: String { PlayerProgress.formatClock(known ? clamp(shown) : shown) }
    private var spring: Animation? { transitions == .full ? Self.spring : nil }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if !pressed {
                    pressed = true
                    withAnimation(spring) { thick = 1 }
                }
                guard known else { return }
                if dragStart == nil {
                    // activeOffsetX ±4, failOffsetY ±14
                    guard abs(v.translation.width) > 4, abs(v.translation.height) < 14 else { return }
                    dragStart = progress
                }
                let d = Scrub.drag(start: dragStart ?? progress, translationX: v.translation.width, width: width)
                overshoot = d.overshoot
                dragFraction = d.fraction
                scrub.drag = d.fraction * duration
            }
            .onEnded { _ in
                pressed = false
                withAnimation(spring) { thick = 0; overshoot = 0 }
                guard dragStart != nil else { return }
                dragStart = nil
                let f = dragFraction
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { progress = f }
                scrub.drag = nil
                seek(clamp(f * duration))
            }
    }

    /// One settle timer for all seeks: with quick seeks only the last one, when it finishes, frees the position.
    private func seek(_ target: Double) {
        let n = scrub.seek(to: target)
        settle?.cancel()
        Task {
            await music.seekNow(to: target)
            guard scrub.release(seq: n) else { return }
            settle?.cancel()
            settle = Task {
                try? await Task.sleep(for: .milliseconds(Scrub.settleMs))
                guard !Task.isCancelled else { return }
                scrub.clearHold(seq: n)
            }
        }
    }
}
