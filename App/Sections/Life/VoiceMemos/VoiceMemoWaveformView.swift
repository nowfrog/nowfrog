import SwiftUI
import NowfrogCore

/// Bars of a recording's levels. `progress` (0…1) colours what has been played; `selection` (0…1) dims the rest.
struct VoiceMemoWaveformView: View {
    let levels: [Float]
    var progress: Double? = nil
    var selection: ClosedRange<Double>? = nil
    var tint: Color = .red
    var barWidth: CGFloat = 2.5
    var spacing: CGFloat = 1.5
    /// Every bar in the tint (the live recording).
    var filled = false

    var body: some View {
        Canvas { context, size in
            let count = max(1, Int(size.width / (barWidth + spacing)))
            let bars = VoiceMemoWaveform.resample(levels.isEmpty ? [0] : levels, to: count)
            let mid = size.height / 2
            for (i, level) in bars.enumerated() {
                let x = CGFloat(i) * (barWidth + spacing)
                let fraction = Double(i) / Double(max(1, count - 1))
                let h = max(2, CGFloat(level) * size.height)
                let rect = CGRect(x: x, y: mid - h / 2, width: barWidth, height: h)
                var color = filled ? tint : Color.secondary.opacity(0.55)
                if let progress, fraction <= progress { color = tint }
                if let selection {
                    color = selection.contains(fraction) ? tint : Color.secondary.opacity(0.25)
                }
                context.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2), with: .color(color))
            }
            if let progress {
                let x = min(size.width - 1, max(0, size.width * progress))
                context.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(tint))
            }
        }
        .accessibilityHidden(true)
    }
}

/// The waveform as a scrubber: drag or tap anywhere to move the playhead.
struct VoiceMemoScrubber: View {
    let levels: [Float]
    let current: TimeInterval
    let duration: TimeInterval
    let seek: (TimeInterval) -> Void
    @State private var dragging: Double?

    var body: some View {
        let progress = dragging ?? (duration > 0 ? current / duration : 0)
        GeometryReader { geo in
            VoiceMemoWaveformView(levels: levels, progress: min(1, max(0, progress)))
                .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            dragging = min(1, max(0, value.location.x / max(1, geo.size.width)))
                        }
                        .onEnded { value in
                            let f = min(1, max(0, value.location.x / max(1, geo.size.width)))
                            seek(f * duration)
                            dragging = nil
                        }
                )
        }
        .frame(height: 90)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(VoiceMemoFormat.duration(current)) of \(VoiceMemoFormat.duration(duration))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: seek(VoiceMemoPlayback.seek(from: current, by: VoiceMemoPlayback.skip, duration: duration))
            case .decrement: seek(VoiceMemoPlayback.seek(from: current, by: -VoiceMemoPlayback.skip, duration: duration))
            @unknown default: break
            }
        }
    }
}

/// The last seconds of a recording in progress, scrolling in from the right.
struct VoiceMemoLiveWaveform: View {
    let levels: [Float]
    var visible = 90

    var body: some View {
        let tail = Array(levels.suffix(visible))
        let padded = [Float](repeating: 0, count: max(0, visible - tail.count)) + tail
        VoiceMemoWaveformView(levels: padded, tint: .red, barWidth: 3, spacing: 2, filled: true)
            .frame(height: 110)
    }
}
