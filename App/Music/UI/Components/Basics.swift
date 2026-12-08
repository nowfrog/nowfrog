import NowfrogCore
import SwiftUI

extension SFTheme {
    static func softText(_ scheme: ColorScheme) -> Color { scheme == .light ? Color(hex: 0x3C3C44) : Color(hex: 0xC8C8D0) }
    /// On-colour tokens (cover pages): text white, secondary white 0.72, separators 0.15, pressed 0.12.
    static let onColorText = Color.white
    static let onColorSecondary = Color.white.opacity(PageColor.onColorSecondaryAlpha)
    static let onColorSeparator = Color.white.opacity(0.15)
    static let playLabel = Color(hex: 0x111114)
    static let likedColor = Color(hex: 0xB0124A)
}

extension Color {
    /// `#rrggbb` (page colours from PageColor).
    init(hexString: String) {
        let c = PageColor.rgb(hexString)
        self.init(red: c.r / 255, green: c.g / 255, blue: c.b / 255)
    }
}

/// "Fade transitions" mode: Reduce Motion or Low Power Mode (SF `appearance.ts` transitionsFor).
/// Press feedback (SF `PressableScale.tsx`): 0.96 for tiles and buttons, 0.98 for rows; springs 160/1 in, 320/0.8 out;
/// no scale in fade mode.
struct PressScaleStyle: ButtonStyle {
    var scale: CGFloat = Press.scale
    @Environment(\.musicTransitions) private var transitions

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? Press.pressedScale(transitions, scale) : 1)
            .animation(configuration.isPressed ? .spring(duration: 0.16, bounce: 0) : .spring(duration: 0.32, bounce: 0.2), value: configuration.isPressed)
    }
}

/// Opacity feedback used by pills and small controls (0.5 – 0.7 pressed).
struct PressOpacityStyle: ButtonStyle {
    var pressed: Double = 0.7
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? pressed : 1)
    }
}

/// Large title inside the content (40/800, tracking −0.6, minimum scale 0.85, row 44, overline 13/600).
struct LargeTitleHeader<Trailing: View>: View {
    let title: String
    var overline: String?
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let overline {
                Text(overline).font(.system(size: 13, weight: .semibold)).foregroundStyle(SFTheme.secondaryText(scheme))
            }
            HStack(spacing: 10) {
                Text(title).font(.system(size: 40, weight: .heavy)).tracking(-0.6)
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .foregroundStyle(SFTheme.text(scheme))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                Spacer(minLength: 0)
                trailing()
            }
            .frame(minHeight: 44)
        }
        .padding(.horizontal, SFTheme.contentMargin)
    }
}

extension LargeTitleHeader where Trailing == EmptyView {
    init(title: String, overline: String? = nil) { self.init(title: title, overline: overline, trailing: { EmptyView() }) }
}

/// Fade under the status bar where the large title scrolls away (inset + 8; background 1 → 0.85 at 55 % → 0).
struct TopFade: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        GeometryReader { g in
            let bg = SFTheme.background(scheme)
            LinearGradient(stops: [.init(color: bg, location: 0), .init(color: bg.opacity(0.85), location: 0.55), .init(color: bg.opacity(0), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: g.safeAreaInsets.top + 8)
                .ignoresSafeArea(edges: .top)
        }
        .allowsHitTesting(false)
    }
}

/// Section header: 20/700, padding top 22 / bottom 8; optional action 15/500 accent.
struct SectionHeader: View {
    let title: String
    var action: (title: String, run: () -> Void)?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 20, weight: .bold)).foregroundStyle(SFTheme.text(scheme))
            Spacer()
            if let action {
                Button(action.title, action: action.run).font(.system(size: 15, weight: .medium))
                    .foregroundStyle(SFTheme.accent(scheme)).buttonStyle(PressOpacityStyle())
            }
        }
        .padding(.top, 22).padding(.bottom, 8)
        .padding(.horizontal, SFTheme.contentMargin)
    }
}

/// Empty or error state: symbol 44, title 20/700, message 15; Retry is an accent pill (28/12, radius 24).
struct SFEmptyState: View {
    let symbol: String
    let title: String
    var message: String?
    var retry: (() -> Void)?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 44)).foregroundStyle(SFTheme.secondaryText(scheme))
            Text(title).font(.system(size: 20, weight: .bold)).foregroundStyle(SFTheme.text(scheme)).multilineTextAlignment(.center)
            if let message {
                Text(message).font(.system(size: 15)).foregroundStyle(SFTheme.secondaryText(scheme)).multilineTextAlignment(.center)
            }
            if let retry {
                Button(action: retry) {
                    Text(SFText.t("common.retry")).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 28).padding(.vertical, 12)
                        .background(SFTheme.accent(scheme), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                }
                .buttonStyle(PressOpacityStyle()).padding(.top, 6)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity)
    }
}

/// Liquid Glass of the Spotifrog world: interactive (touch highlight and bounce) only with Settings › Appearance ›
/// Liquid Glass on and full transitions (SF `effectiveEffects.glassInteractive`).
private struct MusicGlass<S: Shape>: ViewModifier {
    let tint: Color?
    let shape: S
    @Environment(\.musicEffects) private var effects

    func body(content: Content) -> some View {
        let base: Glass = tint.map { Glass.regular.tint($0) } ?? .regular
        content.glassEffect(effects.glassInteractive ? base.interactive() : base, in: shape)
    }
}

extension View {
    func musicGlass<S: Shape>(tint: Color? = nil, in shape: S) -> some View { modifier(MusicGlass(tint: tint, shape: shape)) }
}

private struct MusicZoomKey: EnvironmentKey { static let defaultValue: Namespace.ID? = nil }

extension EnvironmentValues {
    /// Namespace of the zoom transitions from album and playlist tiles to their pages (SF Link.AppleZoom).
    var musicZoom: Namespace.ID? {
        get { self[MusicZoomKey.self] }
        set { self[MusicZoomKey.self] = newValue }
    }
}

extension MusicRoute {
    /// Zoom identity of a cover page's route (nil: pushed normally).
    var zoomID: String? {
        switch self {
        case .album(let id, _): "album:\(id)"
        case .playlist(let id): "playlist:\(id)"
        case .ytplaylist(let id, _): "ytplaylist:\(id)"
        case .liked: "liked"
        case .mix(let id): "mix:\(id)"
        case .artist, .discography, .mood: nil
        }
    }
}

/// Tile artwork the page zooms out of; nothing in fade mode.
private struct ZoomSource: ViewModifier {
    let id: String
    @Environment(\.musicZoom) private var zoom
    @Environment(\.musicTransitions) private var transitions

    func body(content: Content) -> some View {
        if let zoom, transitions == .full { content.matchedTransitionSource(id: id, in: zoom) } else { content }
    }
}

/// Cover page pushed with the zoom from its tile (fade mode: the standard push).
private struct ZoomDestination: ViewModifier {
    let id: String?
    @Environment(\.musicZoom) private var zoom
    @Environment(\.musicTransitions) private var transitions

    func body(content: Content) -> some View {
        if let id, let zoom, transitions == .full { content.navigationTransition(.zoom(sourceID: id, in: zoom)) } else { content }
    }
}

extension View {
    func musicZoomSource(_ route: MusicRoute) -> some View { modifier(ZoomSource(id: route.zoomID ?? "")) }
    func musicZoomDestination(_ route: MusicRoute) -> some View { modifier(ZoomDestination(id: route.zoomID)) }
}
