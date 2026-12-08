import NowfrogCore
import SwiftUI

/// Cover page body (SF `CoverHero.tsx`, `TrackCollectionPage.tsx`; dossier §2.5): the cover pinned at the top at full
/// width, stretching when pulled down; a pre-blurred copy and a dim fade in as the page scrolls; the text overlaps the
/// cover by 120 pt over a band gradient into the page colour; the play buttons move into the bar once the top bar is
/// half visible. Always dark.
struct CoverPage<Cover: View, Header: View, Rows: View>: View {
    let pageColor: Color
    let title: String
    let play: () -> Void
    let shuffle: () -> Void
    @ViewBuilder let cover: (CGFloat) -> Cover
    @ViewBuilder let header: () -> Header
    @ViewBuilder let rows: () -> Rows
    @State private var scroll: CGFloat = 0
    @State private var width: CGFloat = 390
    @State private var topInset: CGFloat = 59
    @Environment(\.musicTransitions) private var transitions

    private static var overlap: CGFloat { 120 }
    private static var fadeAbove: CGFloat { 72 }
    private static var fadeSolid: CGFloat { 96 }

    private var size: CGFloat { width }
    private var pull: CGFloat { max(0, -scroll) }
    private var blurProgress: CGFloat { min(1, max(0, scroll / (0.5 * size))) }
    private var titleTop: CGFloat { (size - topInset - Self.overlap).rounded() }
    /// Top bar: page colour fades in over 24 pt once the content reaches the bar.
    private var topBarProgress: CGFloat { min(1, max(0, (scroll - (titleTop - 24)) / 24)) }

    var body: some View {
        ZStack(alignment: .top) {
            pageColor.ignoresSafeArea()
            coverLayer.ignoresSafeArea(edges: .top)
            // A plain List, so rows get native swipe actions and context menus (SF SwipeActions on every row).
            List {
                VStack(spacing: 0) {
                    Color.clear.frame(height: max(0, titleTop))
                    ZStack(alignment: .top) {
                        band
                        VStack(spacing: 14) {
                            header()
                            PlayButtons(onColor: true, play: play, shuffle: shuffle)
                        }
                        .padding(.top, Self.fadeAbove)
                    }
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
        .background(GeometryReader { g in Color.clear.onAppear { topInset = g.safeAreaInsets.top } })
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                if topBarProgress >= 0.5 { barButtons.transition(.opacity) }
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private var coverLayer: some View {
        let scale = transitions == .full ? (size + pull) / size : 1
        return ZStack {
            cover(size)
            cover(size).blur(radius: 18).opacity(blurProgress)
            Color.black.opacity(0.3 * blurProgress)
        }
        .frame(width: size, height: size)
        .clipped()
        .scaleEffect(scale, anchor: .top)
    }

    /// Band gradient (t = 72/168) ending in the solid page colour.
    private var band: some View {
        let t = Self.fadeAbove / (Self.fadeAbove + Self.fadeSolid)
        return LinearGradient(stops: [
            .init(color: pageColor.opacity(0), location: 0),
            .init(color: pageColor.opacity(0.35 * t), location: 0.15),
            .init(color: pageColor.opacity(0.7 * t), location: 0.5),
            .init(color: pageColor.opacity(t), location: 0.8),
            .init(color: pageColor.opacity(t + (1 - t) * 0.5), location: 0.95),
            .init(color: pageColor, location: 1),
        ], startPoint: .top, endPoint: .bottom)
        .frame(height: Self.fadeAbove + Self.fadeSolid)
        .overlay(alignment: .bottom) { pageColor.frame(height: 1000).offset(y: 1000) }
    }

    private var topBar: some View {
        pageColor.opacity(topBarProgress)
            .frame(height: topInset + 20)
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
    }

    /// Shuffle circle 36 and play pill 60×36 tinted white, symbols 15.
    private var barButtons: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button(action: shuffle) { Image(systemName: "shuffle").font(.system(size: 15, weight: .bold)).frame(width: 36, height: 36) }
                    .glassEffect(.regular.interactive(), in: Circle())
                Button(action: play) {
                    Image(systemName: "play.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(SFTheme.playLabel).frame(width: 60, height: 36)
                }
                .glassEffect(.regular.tint(.white).interactive(), in: Capsule())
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

    var body: some View {
        VStack(spacing: 4) {
            Text(title).font(.system(size: 22, weight: .bold)).multilineTextAlignment(.center).foregroundStyle(SFTheme.onColorText)
            if let subtitle {
                if let subtitleAction {
                    Button(action: subtitleAction) { Text(subtitle).font(.system(size: 16, weight: .medium)) }
                        .buttonStyle(PressOpacityStyle()).foregroundStyle(SFTheme.onColorText)
                } else {
                    Text(subtitle).font(.system(size: 16, weight: .medium)).foregroundStyle(SFTheme.onColorText)
                }
            }
            if let meta { Text(meta).font(.system(size: 14, weight: .medium)).foregroundStyle(SFTheme.onColorSecondary) }
        }
        .padding(.horizontal, SFTheme.contentMargin)
    }
}

/// Hairline separator at white 0.15 with a leading inset (80 for artwork rows, 60 for numbered rows).
struct OnColorSeparator: View {
    var inset: CGFloat = 80
    var body: some View { SFTheme.onColorSeparator.frame(height: 1 / 3).padding(.leading, inset) }
}
