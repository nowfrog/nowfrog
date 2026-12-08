import NowfrogCore
import SwiftUI

/// Colours of the download indicators (SF downloadInk): the theme accent, or white on cover pages (the accent has no
/// contrast on every page colour, e.g. the pink of Liked Songs).
struct DownloadInk {
    var main: Color
    var muted: Color
    /// Base of the ring's track (alpha applied by the ring).
    var track: Color

    static func of(_ scheme: ColorScheme, onColor: Bool) -> DownloadInk {
        if onColor { return DownloadInk(main: .white, muted: .white.opacity(0.72), track: .white) }
        return DownloadInk(main: SFTheme.accent(scheme), muted: SFTheme.secondaryText(scheme), track: scheme == .dark ? .white : Color(red: 0x11 / 255, green: 0x11 / 255, blue: 0x14 / 255))
    }
}

/// Progress ring (SF DownloadRing): track circle plus a clockwise arc from 12 o'clock, round caps.
struct DownloadRing: View {
    let size: CGFloat
    let stroke: CGFloat
    let progress: Double
    let color: Color
    let trackColor: Color

    var body: some View {
        ZStack {
            Circle().stroke(trackColor, lineWidth: stroke)
            Circle().trim(from: 0, to: min(1, max(0, progress)))
                .stroke(color, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.25), value: progress)
        }
        .padding(stroke / 2)
        .frame(width: size, height: size)
    }
}

/// The page button's look (SF DownloadButton): arrow (`arrow.down.circle`), ring with an arrow while downloading,
/// filled circle when done; a shape change morphs (the old shrinks and fades, the new grows with a 380 ms spring,
/// ratio 0.85); fade transitions: cross-fade only. 32 pt, ring 26 / 2.5.
struct DownloadButtonFace: View {
    let shape: DownloadButtonShape
    let fraction: Double
    let ink: DownloadInk
    @Environment(\.musicTransitions) private var transitions

    var body: some View {
        ZStack {
            face(shape).id(shape).transition(transitions == .fade ? .opacity.animation(.easeInOut(duration: 0.18)) : Self.morph)
        }
        .frame(width: 32, height: 32)
        .animation(transitions == .fade ? .easeInOut(duration: 0.18) : .interpolatingSpring(duration: 0.38, bounce: 0.15), value: shape)
    }

    private static var morph: AnyTransition {
        .asymmetric(insertion: .scale(scale: 0.4).combined(with: .opacity.animation(.linear(duration: 0.16))),
                    removal: .scale(scale: 0.4).animation(.linear(duration: 0.18)).combined(with: .opacity.animation(.linear(duration: 0.14))))
    }

    @ViewBuilder
    private func face(_ s: DownloadButtonShape) -> some View {
        switch s {
        case .arrow:
            Image(systemName: "arrow.down.circle").font(.system(size: 22, weight: .medium)).foregroundStyle(ink.main)
        case .filled:
            Image(systemName: "arrow.down.circle.fill").font(.system(size: 22, weight: .medium)).foregroundStyle(ink.main)
        case .ring:
            ZStack {
                DownloadRing(size: 26, stroke: 2.5, progress: fraction, color: ink.main, trackColor: ink.track.opacity(0.18))
                Image(systemName: "arrow.down").font(.system(size: 12, weight: .bold)).foregroundStyle(ink.main)
            }
        }
    }
}

/// Row indicator of a track (SF TrackDownloadBadge, 16 pt): done, ring while downloading, clock queued, exclamation
/// failed; nothing without a download.
struct TrackDownloadBadgeFace: View {
    let status: DownloadStatus?
    let fraction: Double
    let ink: DownloadInk

    var body: some View {
        switch status {
        case nil:
            EmptyView()
        case .done:
            Image(systemName: "arrow.down.circle.fill").font(.system(size: 14)).foregroundStyle(ink.main)
                .frame(width: 16, height: 16).accessibilityLabel(SFText.t("downloads.downloaded"))
        case .downloading:
            DownloadRing(size: 14, stroke: 2, progress: fraction, color: ink.main, trackColor: ink.track.opacity(0.2))
                .frame(width: 16, height: 16)
                .accessibilityElement()
                .accessibilityLabel(SFText.t("downloads.a11y.badgeProgress", ["percent": .number(((fraction * 100) + 0.5).rounded(.down))]))
        case .queued:
            Image(systemName: "clock").font(.system(size: 14)).foregroundStyle(ink.muted)
                .frame(width: 16, height: 16).accessibilityLabel(SFText.t("downloads.a11y.badgeQueued"))
        case .failed:
            Image(systemName: "exclamationmark.circle").font(.system(size: 14)).foregroundStyle(ink.muted)
                .frame(width: 16, height: 16).accessibilityLabel(SFText.t("downloads.a11y.badgeFailed"))
        }
    }
}
