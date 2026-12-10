import NowfrogCore
import SwiftUI

/// Aurora colours of the current track (SF `AuroraBackground.tsx` + core `AuroraPalette`): memory → database →
/// computed from the 16×16 pixels of the 180 px artwork, saved; the track's fallback colours meanwhile.
@MainActor
@Observable
final class AuroraColors {
    private(set) var colors: [String] = []
    @ObservationIgnored private var palette: AuroraPalette?

    init(library: MusicLibrary) {
        let deps = AuroraPaletteDeps(
            getPalette: { try await library.palette($0) },
            savePalette: { url, colors in
                try await library.savePalette(url, colors)
                // the Stats period colours come from these palettes (SF statsLoader.palettesChanged)
                await MainActor.run { StatsLoaders.shared(for: library).palettesChanged() }
            },
            artworkPixels: { await ArtworkPixels.load($0, size: $1) })
        palette = AuroraPalette(deps: deps) { [weak self] colors in
            Task { @MainActor in self?.colors = colors }
        }
    }

    func show(_ track: Track?) {
        guard let palette else { return }
        let t = track.map { PaletteTrack(id: $0.id, artworkUrl: $0.artworkUrl) }
        Task { await palette.show(t) }
    }
}

/// Now Playing background: the live aurora (scrim 0.2 + gradient), or the blurred artwork when the aurora is off.
/// Fills the page as laid out (the window): it never ignores the safe area, see FullCoverBackdrop.
struct PlayerBackdrop: View {
    let track: Track
    let colors: [String]
    @Environment(\.musicEffects) private var effects
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if effects.auroraVisible {
                AuroraView(colors: colors, speed: auroraSpeed(effects.intensity), paused: !effects.auroraAnimated || phase != .active,
                           extendsIntoSafeArea: false)
                    .overlay(Color.black.opacity(0.2))
                    .overlay(LinearGradient(stops: [.init(color: .black.opacity(0.25), location: 0), .init(color: .black.opacity(0.08), location: 0.2),
                                                    .init(color: .black.opacity(0.2), location: 0.55), .init(color: .black.opacity(0.5), location: 1)],
                                            startPoint: .top, endPoint: .bottom))
            } else {
                BlurredBackdrop(url: track.artworkUrl)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Blurred artwork (180 px, radius 60, scale 1.6, 400 ms crossfade) under a 0.45 scrim and a gradient.
struct BlurredBackdrop: View {
    let url: String?

    var body: some View {
        ZStack {
            SFTheme.nowPlayingBackground
            if let source = ArtworkSize.atSize(url, 180, local: { OfflineArtwork.shared.local($0) }).flatMap(URL.init(string:)) {
                AsyncImage(url: source) { phase in
                    if let image = phase.image { image.resizable().aspectRatio(contentMode: .fill) } else { Color.clear }
                }
                .id(source)
                .transition(.opacity.animation(.easeInOut(duration: 0.4)))
                .scaleEffect(1.6)
                .blur(radius: 60)
            }
            Color.black.opacity(0.45)
            LinearGradient(stops: [.init(color: .black.opacity(0.05), location: 0), .init(color: .black.opacity(0.2), location: 0.55),
                                   .init(color: .black.opacity(0.5), location: 1)], startPoint: .top, endPoint: .bottom)
        }
        .clipped()
    }
}

/// Full-screen cover (Settings › Appearance, SF FullCoverBackdrop): a square from the top edge reaching 150 pt under
/// the title (wider than the screen if needed), fading into the cover's page colour over 240 pt, dark scrim at the top.
/// Follows the cover swipe scaled by (width + side) / (2 width).
/// Laid out at the page's fixed size (the window), not by a geometry reader of its own: it is part of the page and
/// moves with it, rigidly, while Now Playing is dragged down.
/// It must never ignore the safe area: the page is offset by the drag, and a view ignoring the safe area inside it
/// stretches back to the screen's top edge while its own top edge is in the status bar band (the first ~59 pt of the
/// drag), so the cover stayed pinned to the screen while the page followed the finger, then snapped down to it. The
/// page already covers the whole window (its host ignores the safe area, the insets are applied by hand).
struct FullCoverBackdrop: View {
    let url: String?
    /// The page (window) size.
    let size: CGSize
    let titleTop: Double
    let swipeX: Double
    let swipeOpacity: Double
    /// Window safe area top (from UIKit: Now Playing ignores the safe area).
    let topInset: Double
    @State private var pageColor = PageColor.fallback

    var body: some View {
        let w = size.width
        let geo = CoverHero.fullCoverGeometry(screenWidth: w, titleTop: titleTop)
        let color = Color(hexString: pageColor)
        ZStack(alignment: .top) {
            color
            SFArtwork(url: url, size: geo.side, radius: 0)
                .frame(width: geo.side, height: geo.side)
                .frame(width: w)
            LinearGradient(colors: [color.opacity(0), color], startPoint: .top, endPoint: .bottom)
                .frame(height: max(0, geo.fadeBottom - geo.fadeTop))
                .offset(y: geo.fadeTop)
            LinearGradient(colors: [.black.opacity(CoverHero.topScrimAlpha), .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: topInset + CoverHero.topScrimBelow)
        }
        .offset(x: swipeX * (w + geo.side) / (2 * max(1, w)))
        .opacity(swipeOpacity)
        .frame(width: w, height: size.height, alignment: .top)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: url) {
            if let url { pageColor = await PageColorCache.pageColor([url]) }
        }
    }
}
