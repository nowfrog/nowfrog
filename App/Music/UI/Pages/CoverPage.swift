import NowfrogCore
import SwiftUI

/// Cover page body (SF `CoverHero.tsx`, `TrackCollectionPage.tsx`; dossier §2.5): the cover pinned at the top at full
/// width, stretching when pulled down; a pre-blurred copy and a dim fade in as the page scrolls; the text overlaps the
/// cover by 120 pt over a band gradient into the page colour; the play buttons move into the bar once the top bar is
/// half visible. Always dark.
struct CoverPage<Cover: View, Header: View, Rows: View>: View {
    let pageColor: Color
    let title: String
    var hasTracks = true
    let play: () -> Void
    let shuffle: () -> Void
    /// Third button "Radio" next to Play and Shuffle (mixes).
    var radio: (() -> Void)? = nil
    @ViewBuilder let cover: (CGFloat) -> Cover
    @ViewBuilder let header: () -> Header
    @ViewBuilder let rows: () -> Rows
    @State private var scroll: CGFloat = 0
    @State private var width: CGFloat = 390
    @State private var topInset: CGFloat = 59
    /// Bottom edge of the header buttons from the start of the band (SF `onButtonsLayout`).
    @State private var buttonsInBand: CGFloat?
    @Environment(\.musicTransitions) private var transitions

    private var size: CGFloat { width }
    private var spacer: CGFloat { CoverHero.spacerHeight(coverSize: size, top: topInset) }
    private var barThreshold: Double { hasTracks ? buttonsInBand.map { spacer + $0 } ?? .nan : .nan }
    private var effects: (blur: Double, dim: Double) { CoverHero.scrollEffects(scrolled: scroll, range: size * 0.5) }
    private var barProgress: Double { CoverHero.topBarProgress(scrolled: scroll, buttonsBottom: barThreshold, range: CoverHero.topBarFadeRange) }
    private var barBackground: Double { CoverHero.topBarBackgroundProgress(scrolled: scroll, titleTop: spacer, buttonsBottom: barThreshold) }

    var body: some View {
        ZStack(alignment: .top) {
            pageColor.ignoresSafeArea()
            coverLayer.ignoresSafeArea(edges: .top)
            // A plain List, so rows get native swipe actions and context menus (SF SwipeActions on every row).
            List {
                VStack(spacing: 0) {
                    Color.clear.frame(height: spacer)
                    VStack(spacing: 14) {
                        header()
                        PlayButtons(onColor: true, play: play, shuffle: shuffle, radio: radio)
                            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("band")).maxY } action: { buttonsInBand = $0 }
                    }
                    .padding(.top, CoverHero.fadeAbove)
                    .frame(maxWidth: .infinity, minHeight: CoverHero.fadeAbove + CoverHero.fadeSolid, alignment: .top)
                    // the band, then solid page colour down to the first song: a header taller than the band left a
                    // see-through strip there, where the fixed cover showed with hard edges once scrolled
                    .background(alignment: .top) {
                        VStack(spacing: 0) {
                            band
                            pageColor
                        }
                    }
                    .coordinateSpace(.named("band"))
                }
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                rows()
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(pageColor)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in scroll = y }
            topBar
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { width = $0.width }
        // kept up to date (the navigation bar may not be laid out yet at the first pass): the band must start where
        // the cover is
        .background(GeometryReader { g in Color.clear.onChange(of: g.safeAreaInsets.top, initial: true) { _, top in topInset = top } })
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                // touchable and visible to VoiceOver from half of the fade (SF BAR_CONTROLS_AT)
                if barProgress > 0 {
                    barButtons.opacity(barProgress).allowsHitTesting(barProgress >= 0.5)
                        .accessibilityHidden(barProgress < 0.5)
                }
            }
        }
        .environment(\.colorScheme, .dark)
    }

    /// Cover fixed under the list: grows from its top edge when pulled down (moves with the content in fade mode),
    /// blurred copy and black veil over half its height of scrolling, black scrim at the top. Its part under the
    /// texts fades out into the page colour behind it, so it never ends on a hard edge (whatever the band covers).
    private var coverLayer: some View {
        let m = CoverHero.motion(scrolled: scroll, height: size, elastic: transitions == .full)
        let pullOffset = scroll < 0 && transitions != .full ? -scroll : 0
        return ZStack(alignment: .top) {
            cover(size)
            cover(size).blur(radius: CoverHero.blurRadius).opacity(effects.blur)
            Color.black.opacity(effects.dim)
            LinearGradient(colors: [.black.opacity(CoverHero.topScrimAlpha), .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: topInset + CoverHero.topScrimBelow)
        }
        .frame(width: size, height: size)
        .clipped()
        .mask { coverFade }
        .scaleEffect(m.scale, anchor: .top)
        .offset(y: pullOffset)
    }

    /// Mask of the cover: opaque, then over the part under the texts an eased fade to nothing (no visible ramp ends).
    private var coverFade: some View {
        let start = size > 0 ? min(1, max(0, (size - CoverHero.textOverlap) / size)) : 1
        let ramp: [(Double, Double)] = [(0, 1), (0.25, 0.9), (0.5, 0.6), (0.75, 0.25), (1, 0)]
        let stops = [Gradient.Stop(color: .black, location: 0)]
            + ramp.map { Gradient.Stop(color: .black.opacity($0.1), location: start + (1 - start) * $0.0) }
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }

    /// Band gradient (SF `coverFadeStops`) ending in the solid page colour.
    private var band: some View {
        LinearGradient(stops: CoverHero.fadeStops().map { .init(color: pageColor.opacity($0.alpha), location: $0.location) },
                       startPoint: .top, endPoint: .bottom)
            .frame(height: CoverHero.fadeAbove + CoverHero.fadeSolid)
    }

    /// Top bar background (SF `CoverTopBar`): page colour solid down to the inset, then a short fade, height top + 20.
    private var topBar: some View {
        let height = topInset + CoverHero.topBarFade
        let solid = min(1, max(0, topInset / height))
        return LinearGradient(stops: [.init(color: pageColor, location: 0), .init(color: pageColor.opacity(0.96), location: solid),
                                      .init(color: pageColor.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
            .frame(height: height)
            .opacity(barBackground)
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
    }

    /// Shuffle circle 36 and play pill 60×36 tinted white, symbols 15.
    private var barButtons: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button(action: shuffle) { Image(systemName: "shuffle").font(.system(size: 15, weight: .bold)).frame(width: 36, height: 36) }
                    .musicGlass(in: Circle())
                Button(action: play) {
                    Image(systemName: "play.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(SFTheme.playLabel).frame(width: 60, height: 36)
                }
                .musicGlass(tint: .white, in: Capsule())
            }
        }
        .accessibilityLabel(SFText.t("common.playTitle", ["title": .string(title)]))
    }
}

/// Header text on colour: title 22/700 centred, subtitle 16/500, meta 14/500.
struct CoverHeaderText: View {
    let title: String
    var subtitle: String?
    var meta: String?
    var subtitleAction: (() -> Void)?
    /// Subtitle in the secondary on-colour (mix pages: the mix's artists, SF TrackCollectionPage).
    var subtitleSecondary = false

    var body: some View {
        VStack(spacing: 4) {
            Text(title).font(.sf(22, weight: .bold)).multilineTextAlignment(.center).foregroundStyle(SFTheme.onColorText)
            if let subtitle {
                if let subtitleAction {
                    Button(action: subtitleAction) { Text(subtitle).font(.sf(16, weight: .medium)) }
                        .buttonStyle(PressOpacityStyle()).foregroundStyle(SFTheme.onColorText)
                } else {
                    Text(subtitle).font(.sf(16, weight: .medium)).multilineTextAlignment(.center).lineLimit(2)
                        .foregroundStyle(subtitleSecondary ? SFTheme.onColorSecondary : SFTheme.onColorText)
                }
            }
            if let meta { Text(meta).font(.sf(14, weight: .medium)).foregroundStyle(SFTheme.onColorSecondary) }
        }
        .padding(.horizontal, SFTheme.contentMargin)
    }
}

/// Hairline separator at white 0.15 with a leading inset (80 for artwork rows, 60 for numbered rows).
struct OnColorSeparator: View {
    var inset: CGFloat = 80
    var body: some View { SFTheme.onColorSeparator.frame(height: 1 / 3).padding(.leading, inset) }
}
