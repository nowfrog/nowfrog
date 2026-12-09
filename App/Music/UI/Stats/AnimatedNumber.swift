import NowfrogCore
import SwiftUI

/// Number counting up to `value` in 900 ms ease-out cubic (SF `ui/stats/AnimatedNumber.tsx`): from 0 when it
/// appears, then from the number on screen to the new one. `format` gets the whole number to show; by default the
/// integer with the language's thousands separator (as `SFFormats.number`: Italian "1000" but "10.000"). With fade
/// transitions the value shows at once. Its space is the final value's (an invisible text sizes it); tabular digits;
/// VoiceOver reads the final value. Style it like a Text: `.font(.sf(34, weight: .heavy))`, `.foregroundStyle(...)`.
struct AnimatedNumber: View {
    let value: Double
    var format: ((Int) -> String)?
    /// Where the counting text sits inside the final value's box (SF: the style's text alignment).
    var alignment: Alignment = .leading
    @Environment(\.musicTransitions) private var transitions
    /// Number on screen (animated); nil until the first value arrives.
    @State private var shown: Double?

    /// Thousands separator and minimum grouping digits of the language, computed once.
    private static let grouping: (group: String, minGrouping: Int) = {
        let formats = SFText.formats
        return ChartGeometry.digitGrouping { formats.number($0, maxFractionDigits: 0) }
    }()

    private var target: Double { value.isFinite ? value : 0 }

    private var toText: (Int) -> String {
        if let format { return format }
        let g = Self.grouping
        return { ChartGeometry.groupDigits($0, group: g.group, minGrouping: g.minGrouping) }
    }

    var body: some View {
        let text = toText
        let finalText = text(Int(jsRound(target)))
        let current = shown ?? (transitions == .fade ? target : 0)
        ZStack(alignment: alignment) {
            Text(finalText).monospacedDigit().lineLimit(1).hidden()
            CountingText(value: current, toText: text)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(finalText)
        .onChange(of: target, initial: true) { _, new in count(to: new) }
    }

    private func count(to new: Double) {
        if transitions == .fade {
            shown = new
        } else {
            withAnimation(StatsMotion.count) { shown = new }
        }
    }
}

/// The counting text: SwiftUI interpolates `value` frame by frame, the text shows its rounded integer.
private struct CountingText: View, Animatable {
    var value: Double
    let toText: (Int) -> String

    nonisolated var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View {
        Text(toText(Int(jsRound(value)))).monospacedDigit().lineLimit(1)
    }
}
