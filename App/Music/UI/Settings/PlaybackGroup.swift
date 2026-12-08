import NowfrogCore
import SwiftUI

/// Playback (SF settings.tsx PlaybackGroup): the Transitions mode as a one-line menu (four entries do not fit a
/// segmented control) and, with Crossfade, its duration (1–12 s, step 1). The slider follows the finger while dragging;
/// the store saves 400 ms after the last change. The footer follows the mode.
struct PlaybackGroup: View {
    let playback: MusicPlayback
    @State private var dragValue: Double?
    @Environment(\.colorScheme) private var scheme

    private static let modes: [(TransitionMode, String)] = [
        (.off, "settings.playback.transition.off"), (.fade, "settings.playback.transition.fade"),
        (.automix, "settings.playback.transition.automix"), (.dj, "settings.playback.transition.dj"),
    ]

    var body: some View {
        let values = playback.settings
        let shown = dragValue ?? Double(values.fadeSec)
        Section {
            Picker(selection: Binding(get: { values.transition }, set: { playback.setTransition($0) })) {
                ForEach(Self.modes, id: \.0) { mode, key in Text(SFText.t(key)).tag(mode) }
            } label: {
                Text(SFText.t("settings.playback.transitions")).font(.sf(16, weight: .semibold))
            }
            .pickerStyle(.menu)
            .tint(SFTheme.accent(scheme))
            .accessibilityLabel(SFText.t("settings.playback.transitionsLabel"))
            if values.transition == .fade {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(SFText.t("settings.playback.fadeDuration")).font(.sf(16, weight: .semibold))
                        Spacer()
                        Text(Self.seconds(shown)).font(.sf(16)).foregroundStyle(SFTheme.secondaryText(scheme)).monospacedDigit()
                    }
                    Slider(value: Binding(get: { shown }, set: { v in
                        if dragValue != nil { dragValue = v.rounded() }
                        playback.setFadeSec(v)
                    }), in: Double(AutoMixSettings.fadeSecMin)...Double(AutoMixSettings.fadeSecMax), step: 1) { editing in
                        dragValue = editing ? shown : nil
                    }
                    .tint(SFTheme.accent(scheme))
                    .accessibilityLabel(SFText.t("settings.playback.fadeDuration"))
                    .accessibilityValue(Self.seconds(shown))
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text(SFText.t("settings.playback.title").uppercased()).font(.sf(13, weight: .semibold))
        } footer: {
            Text(SFText.t(Self.footerKey(values.transition))).font(.sf(13)).lineSpacing(2)
        }
    }

    static func footerKey(_ mode: TransitionMode) -> String {
        switch mode {
        case .dj: "settings.playback.footerDj"
        case .automix: "settings.playback.footerSafe"
        case .off, .fade: "settings.playback.footer"
        }
    }

    static func seconds(_ v: Double) -> String {
        SFText.t("settings.playback.seconds", ["count": .string(String(Int(v.rounded())))])
    }
}
