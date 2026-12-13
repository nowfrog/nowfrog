import SwiftUI

/// Apple's ruler slider: tick marks scroll under a fixed centre line as the finger drags; the ticks between 0 and the
/// value are brighter, a dot marks 0. A selection haptic on every tick, a firmer one when the value reaches 0 (where it
/// snaps a little), VoiceOver adjustable.
struct PhotoEditDial: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    /// Units between two ticks.
    var step: Double = 2
    /// Points between two ticks.
    var spacing: CGFloat = 7
    /// Every n-th tick is long.
    var majorEvery: Int = 5
    /// Called with true when a drag begins, false when it ends (the editor records an undo step then).
    var onEditingChanged: (Bool) -> Void = { _ in }
    var accessibilityName: String = "Value"

    @State private var dragStart: Double?
    @State private var tick = 0
    @State private var zeroHit = 0

    private var pointsPerUnit: CGFloat { spacing / CGFloat(step) }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let value = self.value, range = self.range, step = self.step, spacing = self.spacing, major = self.majorEvery
            ZStack {
                Canvas { ctx, size in
                    Self.draw(&ctx, size: size, value: value, range: range, step: step, spacing: spacing, majorEvery: major)
                }
                Capsule()
                    .fill(Color.yellow)
                    .frame(width: 2.5, height: 30)
                    .position(x: size.width / 2, y: size.height / 2)
            }
        }
        .frame(height: 44)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { g in
                    if dragStart == nil {
                        dragStart = value
                        onEditingChanged(true)
                    }
                    var v = (dragStart ?? value) - Double(g.translation.width / pointsPerUnit)
                    v = min(max(v, range.lowerBound), range.upperBound)
                    if range.contains(0), abs(v) < step * 0.6 { v = 0 }
                    set(v)
                }
                .onEnded { _ in
                    dragStart = nil
                    onEditingChanged(false)
                }
        )
        .sensoryFeedback(.selection, trigger: tick)
        .sensoryFeedback(.impact(weight: .medium), trigger: zeroHit)
        .accessibilityElement()
        .accessibilityLabel(accessibilityName)
        .accessibilityValue("\(Int(value.rounded()))")
        .accessibilityAdjustableAction { direction in
            onEditingChanged(true)
            switch direction {
            case .increment: set(min(range.upperBound, value + step * 5))
            case .decrement: set(max(range.lowerBound, value - step * 5))
            default: break
            }
            onEditingChanged(false)
        }
    }

    private func set(_ v: Double) {
        let old = value
        guard v != old else { return }
        let crossedZero = range.contains(0) && range.lowerBound < 0 && ((old < 0 && v >= 0) || (old > 0 && v <= 0))
        if crossedZero || (v == 0 && old != 0) {
            zeroHit += 1
        } else if Int((old / step).rounded(.down)) != Int((v / step).rounded(.down)) {
            tick += 1
        }
        value = v
    }

    private nonisolated static func draw(_ ctx: inout GraphicsContext, size: CGSize, value: Double, range: ClosedRange<Double>,
                                         step: Double, spacing: CGFloat, majorEvery: Int) {
        let mid = size.width / 2
        let ppu = spacing / CGFloat(step)
        let visibleLow = value - Double(mid / ppu) - step
        let visibleHigh = value + Double(mid / ppu) + step
        let low = max(range.lowerBound, visibleLow), high = min(range.upperBound, visibleHigh)
        guard low <= high else { return }
        var i = Int((low / step).rounded(.up))
        let last = Int((high / step).rounded(.down))
        let litLow = min(0, value), litHigh = max(0, value)
        while i <= last {
            let u = Double(i) * step
            let x = mid + CGFloat(u - value) * ppu
            let major = i % majorEvery == 0
            let lit = range.contains(0) && u >= litLow - 1e-9 && u <= litHigh + 1e-9 && value != 0
            let fade = max(0.15, 1 - abs(x - mid) / max(mid, 1) * 0.85)
            let len: CGFloat = major ? 18 : 10
            var p = Path()
            p.move(to: CGPoint(x: x, y: size.height / 2 - len / 2))
            p.addLine(to: CGPoint(x: x, y: size.height / 2 + len / 2))
            ctx.stroke(p, with: .color(.white.opacity(Double((lit ? 0.95 : 0.4) * fade))), lineWidth: major ? 1.5 : 1)
            i += 1
        }
        if range.contains(0) {
            let x0 = mid - CGFloat(value) * ppu
            if x0 >= 0, x0 <= size.width {
                let dot = CGRect(x: x0 - 2, y: size.height / 2 - 17, width: 4, height: 4)
                ctx.fill(Path(ellipseIn: dot), with: .color(.white.opacity(0.9)))
            }
        }
    }
}

/// A circular tool button with a ring showing the tool's value (−1…1; clockwise for positive, like Photos).
struct PhotoEditToolButton: View {
    let symbol: String
    /// −1…1 (a full ring is ±1).
    let value: Double
    let selected: Bool
    var size: CGFloat = 52

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.white.opacity(selected ? 0.2 : 0.08))
            Circle()
                .stroke(Color.white.opacity(0.22), lineWidth: 2)
            if abs(value) > 0.0005 {
                Circle()
                    .trim(from: 0, to: min(abs(value), 1))
                    .stroke(selected ? Color.yellow : Color.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .scaleEffect(x: value < 0 ? -1 : 1, y: 1)
            }
            Image(systemName: symbol)
                .font(.system(size: size * 0.36, weight: .medium))
                .foregroundStyle(selected ? Color.yellow : Color.white.opacity(0.85))
        }
        .frame(width: size, height: size)
        .padding(2)
    }
}
