import NowfrogCore
import SwiftUI

/// Play and Shuffle (SF `PlayButtons.tsx`): glass container spacing 8, gap 12, padding horizontal 20; buttons height 48,
/// radius 24, flex 1; label 16/700, symbol 16; pressed scale 0.92 and opacity 0.7. On colour: play is white with a
/// #111114 label; otherwise accent.
struct PlayButtons: View {
    var onColor = false
    let play: () -> Void
    let shuffle: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 12) {
                Button(action: play) {
                    label("play.fill", SFText.t("common.play"), onColor ? SFTheme.playLabel : .white)
                }
                .buttonStyle(PlayButtonStyle())
                .glassEffect(.regular.tint(onColor ? .white : SFTheme.accent(scheme)).interactive(), in: Capsule())

                Button(action: shuffle) {
                    label("shuffle", SFText.t("common.shuffle"), onColor ? .white : SFTheme.accent(scheme))
                }
                .buttonStyle(PlayButtonStyle())
                .glassEffect(.regular.interactive(), in: Capsule())
            }
        }
        .padding(.horizontal, 20)
    }

    private func label(_ symbol: String, _ text: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 16, weight: .bold))
            Text(text).font(.system(size: 16, weight: .bold))
        }
        .foregroundStyle(color)
        .frame(maxWidth: .infinity).frame(height: 48)
        .contentShape(Capsule())
    }
}

struct PlayButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.92 : 1).opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Filter chips (SF `FilterChips.tsx`): height 34, radius 17, 14/600, selected chip accent; tapping the selected chip
/// clears the filter.
struct FilterChips<Value: Hashable>: View {
    let options: [(value: Value, label: String)]
    @Binding var selection: Value?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(options, id: \.value) { option in
                    let selected = option.value == selection
                    Button { selection = selected ? nil : option.value } label: {
                        Text(option.label).font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(selected ? .white : SFTheme.text(scheme))
                            .padding(.horizontal, 14).frame(height: 34)
                            .background(selected ? SFTheme.accent(scheme) : SFTheme.fill(scheme), in: Capsule())
                    }
                    .buttonStyle(PressOpacityStyle())
                }
            }
            .padding(.horizontal, SFTheme.contentMargin)
        }
    }
}
