import SwiftUI
import NowfrogCore

/// A long task's progress, for any section (`TaskProgress` from NowfrogCore): a real bar when the work can be
/// counted ("Sending changes… 3/7"), an indeterminate one with the stage otherwise, then the result line (green
/// check) or the error (red). Tapping a finished line dismisses it.
struct TaskProgressView: View {
    let progress: TaskProgress
    var onDismiss: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch progress.phase {
            case .running:
                Text(progress.line)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .monospacedDigit()
                if let fraction = progress.fraction {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                        .animation(.easeOut(duration: 0.25), value: fraction)
                } else {
                    IndeterminateBar()
                }
            case .finished:
                Label(progress.line, systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.green)
                    .lineLimit(3)
            case .failed:
                Label(progress.line, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.red)
                    .lineLimit(4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 12, style: .continuous))
        .contentShape(.rect)
        .onTapGesture { if !progress.isRunning { onDismiss?() } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(progress.line)
        .accessibilityValue(progress.fraction.map { "\(Int(($0 * 100).rounded())) percent" } ?? "")
        .accessibilityAddTraits(progress.isRunning ? .updatesFrequently : [])
    }
}

/// A linear bar for work that can't be counted: a segment sweeping across the track (SwiftUI's own indeterminate
/// `ProgressView` is a spinner on iOS).
struct IndeterminateBar: View {
    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
            GeometryReader { geo in
                let width = geo.size.width
                let segment = width * 0.3
                Capsule().fill(Color(.tertiarySystemFill))
                Capsule().fill(Color.accentColor)
                    .frame(width: segment)
                    .offset(x: -segment + (width + segment) * t)
            }
            .clipShape(Capsule())
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}
