import NowfrogCore
import SwiftUI
import UIKit

// SF ui/palettes.ts (core/visual/palettes.ts), ui/veil.ts, ui/MixArtwork.tsx, ui/MoodGrid.tsx, ui/MediaTile.tsx,
// ui/FamiliaritySlider.tsx, ui/SectionBody.tsx, ui/InlineRetry.tsx.

/// Colours of a coloured tile (mockups Radio.dc.html and Main.dc.html, classes .c1 … .c6): a dark base, two radial
/// blobs (or a blob and a linear gradient) over it, and the brightest colour (shadows, veils).
struct TilePalette {
    enum Layer {
        /// CSS `radial-gradient(circle at x y, color 0%, transparent stop)`, farthest-corner size.
        case radial(UInt32, alpha: Double = 1, x: CGFloat, y: CGFloat, stop: CGFloat)
        /// CSS `linear-gradient(<angle>deg, from 0%, to 100%)`.
        case linear(angle: Double, from: UInt32, to: UInt32)
    }

    let base: UInt32
    /// In CSS order: the first is drawn on top.
    let layers: [Layer]
    let accent: UInt32

    var accentColor: Color { Color(hex: accent) }
    /// `#rrggbb` of the accent (page colour of a mix).
    var accentHex: String { String(format: "#%06X", accent) }

    /// Mix 1, 2, 3 = .c1, .c2, .c3 as in the mockup; Weekly = .c6 (the last); moods and moments rotate.
    static let all: [TilePalette] = [
        TilePalette(base: 0x1B1030, layers: [.radial(0xFF8A5B, x: 0.30, y: 0.30, stop: 0.60), .radial(0x7B2FF7, x: 0.75, y: 0.70, stop: 0.65)], accent: 0x7B2FF7),
        TilePalette(base: 0x06162E, layers: [.radial(0x38E1C6, x: 0.70, y: 0.25, stop: 0.55), .radial(0x1E5BFF, x: 0.20, y: 0.80, stop: 0.60)], accent: 0x1E5BFF),
        TilePalette(base: 0x2A0F14, layers: [.radial(0xFFD25A, x: 0.40, y: 0.60, stop: 0.55), .radial(0xFF3D7F, x: 0.85, y: 0.15, stop: 0.50)], accent: 0xFF3D7F),
        TilePalette(base: 0x071E16, layers: [.radial(0x5BE68C, x: 0.25, y: 0.70, stop: 0.55), .radial(0x1E8BFF, x: 0.80, y: 0.20, stop: 0.55)], accent: 0x1E8BFF),
        TilePalette(base: 0x0E0E14, layers: [.radial(0xF5F5F7, x: 0.50, y: 0.40, stop: 0.35), .linear(angle: 200, from: 0x3A3A48, to: 0x0E0E14)], accent: 0x3A3A48),
        TilePalette(base: 0x200A1E, layers: [.radial(0xFF5BD1, x: 0.25, y: 0.25, stop: 0.55), .radial(0xFFB35B, x: 0.80, y: 0.80, stop: 0.55)], accent: 0xFF5BD1),
    ]

    static func at(_ index: Int) -> TilePalette { all[((index % all.count) + all.count) % all.count] }

    /// Colour of a generated playlist, always the same for the same id (Home.mixPaletteIndex).
    static func mix(_ id: String) -> TilePalette { at(Home.mixPaletteIndex(id, all.count)) }
}

/// The palette drawn as a tile's background (base, then the CSS layers bottom to top).
struct PaletteFill: View {
    let palette: TilePalette

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack {
                Color(hex: palette.base)
                ForEach(Array(palette.layers.enumerated().reversed()), id: \.offset) { _, layer in
                    switch layer {
                    case let .radial(color, alpha, x, y, stop):
                        let cx = x * w, cy = y * h
                        let corner = (max(cx, w - cx) * max(cx, w - cx) + max(cy, h - cy) * max(cy, h - cy)).squareRoot()
                        RadialGradient(colors: [Color(hex: color).opacity(alpha), Color(hex: color).opacity(0)],
                                       center: UnitPoint(x: x, y: y), startRadius: 0, endRadius: max(1, corner * stop))
                    case let .linear(angle, from, to):
                        let a = angle * .pi / 180
                        let dx = sin(a), dy = -cos(a)
                        // CSS gradient line: through the centre, long enough that the corners reach 0 % and 100 %
                        let len = abs(w * dx) + abs(h * dy)
                        let ux = w > 0 ? dx * len / 2 / w : 0, uy = h > 0 ? dy * len / 2 / h : 0
                        LinearGradient(colors: [Color(hex: from), Color(hex: to)],
                                       startPoint: UnitPoint(x: 0.5 - ux, y: 0.5 - uy), endPoint: UnitPoint(x: 0.5 + ux, y: 0.5 + uy))
                    }
                }
            }
        }
    }
}

/// Side veil of a tile with an image under it (Weekly mosaic, mood and genre tiles): almost full on the left where the
/// white name sits, light on the right so the image shows (SF `sideVeil`).
struct SideVeil: View {
    let color: Color
    var body: some View {
        LinearGradient(stops: [.init(color: color.opacity(0.94), location: 0), .init(color: color.opacity(0.7), location: 0.45),
                               .init(color: color.opacity(0.2), location: 1)],
                       startPoint: .leading, endPoint: .trailing)
            .allowsHitTesting(false)
    }
}

/// Cover of a mix or of the Weekly (SF `MixArtwork`): palette from the id, the first tracks' covers over the whole
/// surface (2×2 with 4, else the first), a veil of the same colour at the bottom with the name on it. Margins and text
/// scale with the side (reference 156).
struct MixArtwork: View {
    let id: String
    let urls: [String]
    let size: CGFloat
    let radius: CGFloat
    var label: String?

    var body: some View {
        let palette = TilePalette.mix(id)
        let k = size / 156
        ZStack(alignment: .bottomLeading) {
            PaletteFill(palette: palette)
            if urls.count >= 4 {
                VStack(spacing: 0) {
                    HStack(spacing: 0) { cover(urls[0]); cover(urls[1]) }
                    HStack(spacing: 0) { cover(urls[2]); cover(urls[3]) }
                }
            } else if let first = urls.first {
                SFArtwork(url: first, size: size, radius: 0, placeholder: false)
            }
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                LinearGradient(stops: [.init(color: palette.accentColor.opacity(0), location: 0),
                                       .init(color: palette.accentColor.opacity(0.55), location: 0.45),
                                       .init(color: palette.accentColor.opacity(0.92), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: size * 0.55)
            }
            if let label {
                Text(label).font(.system(size: (19 * k).rounded(), weight: .heavy)).tracking(-0.4)
                    .foregroundStyle(.white).lineLimit(2)
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .padding(.horizontal, 12 * k).padding(.bottom, 10 * k)
                    .dynamicTypeSize(.large)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    private func cover(_ url: String) -> some View { SFArtwork(url: url, size: size / 2, radius: 0, placeholder: false) }
}

/// An image filling a rectangle (mood covers are not square), from the artwork cache.
struct CoverFill: View {
    let url: String
    let width: CGFloat
    let height: CGFloat
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    private var source: String? { ArtworkSize.atSize(url, ArtworkSize.bucket(Int((width * displayScale).rounded(.up)))) }

    var body: some View {
        let cached = source.flatMap { ArtworkImageCache.shared.image($0) }
        ZStack {
            if let shown = cached ?? image {
                Image(uiImage: shown).resizable().aspectRatio(contentMode: .fill)
                    .transition(.opacity.animation(.easeInOut(duration: 0.25)))
            }
        }
        .frame(width: width, height: height)
        .clipped()
        .task(id: source) {
            guard let source, ArtworkImageCache.shared.image(source) == nil else { return }
            let px = ArtworkSize.bucket(Int((width * displayScale).rounded(.up)))
            image = await ArtworkImageCache.shared.load(source, px: px)
        }
    }
}

/// A tile of "For every moment" and "Moods & genres".
struct MoodTileItem: Equatable {
    let title: String
    let params: String
}

/// Two-column grid of coloured tiles with the name at the bottom left (SF `MoodGrid`: 88 high, radius 16, gap 12). Under
/// the colour the cover of the mood's first playlist (asked once and saved), veiled by the tile's colour; until it
/// arrives, or without one, only the colour.
struct MoodGrid: View {
    static let tileHeight: CGFloat = 88
    static let gap: CGFloat = 12
    let ui: MusicUI
    let tiles: [MoodTileItem]
    let palette: (MoodTileItem, Int) -> Int
    let hint: String
    let onPress: (MoodTileItem) -> Void
    /// Search's category tiles are taller, rounder and with a bigger label (100, 14, 17).
    var tileHeight: CGFloat = MoodGrid.tileHeight
    var radius: CGFloat = 16
    var labelSize: CGFloat = 16
    @State private var covers: [String: String?] = [:]
    @State private var width: CGFloat = 390

    var body: some View {
        let tileWidth = ((width - SFTheme.contentMargin * 2 - Self.gap) / 2).rounded(.down)
        let rows = stride(from: 0, to: tiles.count, by: 2).map { Array(tiles.indices[$0..<min($0 + 2, tiles.count)]) }
        VStack(alignment: .leading, spacing: Self.gap) {
            ForEach(rows, id: \.first) { row in
                HStack(spacing: Self.gap) {
                    ForEach(row, id: \.self) { i in tile(i, width: tileWidth) }
                }
            }
        }
        .padding(.horizontal, SFTheme.contentMargin)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .task(id: tiles.map(\.params)) {
            for await known in ui.discovery.images(.mood, tiles.map(\.params)) { covers = known }
        }
    }

    private func tile(_ i: Int, width: CGFloat) -> some View {
        let item = tiles[i]
        let colors = TilePalette.at(palette(item, i))
        let cover = covers[item.params] ?? nil
        return Button { onPress(item) } label: {
            ZStack(alignment: .bottomLeading) {
                PaletteFill(palette: colors)
                if let cover {
                    CoverFill(url: cover, width: width, height: tileHeight)
                    SideVeil(color: colors.accentColor)
                }
                Text(item.title).font(.sf(labelSize, weight: .heavy)).tracking(-0.2).foregroundStyle(.white)
                    .lineLimit(2).multilineTextAlignment(.leading)
                    .padding(.horizontal, 12).padding(.bottom, 10)
            }
            .frame(width: width, height: tileHeight)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
        .buttonStyle(PressOpacityStyle())
        .accessibilityLabel(item.title)
        .accessibilityHint(hint)
    }
}

/// Tile of an album, playlist or track in horizontal carousels (SF `MediaTile`): artwork radius 12, gap 5, title 14/600,
/// subtitle 13 (2 pt closer).
struct MediaTile<Art: View>: View {
    let title: String
    var subtitle: String?
    let size: CGFloat
    @ViewBuilder let artwork: () -> Art
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            artwork()
            Text(title).font(.sf(14, weight: .semibold)).foregroundStyle(SFTheme.text(scheme)).lineLimit(1)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle).font(.sf(13)).foregroundStyle(SFTheme.secondaryText(scheme)).lineLimit(1).padding(.top, -2)
            }
        }
        .frame(width: size, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// Horizontal carousel (gap 12, side margins 20).
struct Carousel<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: spacing) { content() }
                .padding(.horizontal, SFTheme.contentMargin)
        }
    }
}

/// Familiar ↔ Unknown slider of radio and autoplay (SF `FamiliaritySlider`): "Familiar" (text colour) on the left,
/// "Unfamiliar" (72 %) on the right above the native slider (Liquid Glass on iOS 26). While dragging it shows the
/// finger's value, never a value of the store.
struct FamiliaritySlider: View {
    let value: Double
    let onChange: (Double) -> Void
    /// Word before "Familiar" ("Radio · Familiar" on Now Playing).
    var leading: String?
    @State private var dragValue: Double?
    @Environment(\.colorScheme) private var scheme

    private var shown: Double { dragValue ?? value }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 12) {
                Text(leading.map { SFText.t("familiarity.withLeading", ["leading": .string($0)]) } ?? SFText.t("familiarity.familiar"))
                Spacer(minLength: 0)
                Text(SFText.t("familiarity.unfamiliar")).opacity(0.72)
            }
            .font(.sf(13, weight: .semibold))
            .foregroundStyle(SFTheme.text(scheme))
            .accessibilityHidden(true)
            Slider(value: Binding(get: { shown }, set: { v in
                if dragValue != nil { dragValue = v }
                onChange(v)
            }), in: 0...1) { editing in
                dragValue = editing ? shown : nil
            }
            .tint(SFTheme.accent(scheme))
            .frame(height: 34)
            .accessibilityLabel(SFText.t("familiarity.label"))
            .accessibilityValue(Self.spoken(shown))
        }
    }

    /// Where the thumb is between the two ends, for VoiceOver.
    static func spoken(_ v: Double) -> String {
        if v <= 0.15 { return SFText.t("familiarity.familiar") }
        if v >= 0.85 { return SFText.t("familiarity.unfamiliar") }
        return SFText.t("familiarity.towardUnfamiliar", ["percent": .number((v * 100).rounded())])
    }
}

/// A section's error (SF `InlineRetry`): a compact row with the message and Retry, without blocking the page.
struct InlineRetry: View {
    let retry: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark").font(.system(size: 18)).foregroundStyle(SFTheme.secondaryText(scheme))
            Text(SFText.t("errors.section.failed")).font(.system(size: 15)).foregroundStyle(SFTheme.secondaryText(scheme))
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: retry) {
                Text(SFText.t("common.retry")).font(.sf(15, weight: .semibold)).foregroundStyle(SFTheme.accent(scheme))
            }
            .buttonStyle(PressOpacityStyle(pressed: 0.5))
            .accessibilityHint(SFText.t("errors.section.retryHint"))
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(SFTheme.fill(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, SFTheme.contentMargin)
    }
}

/// Content of a section loaded from the network (SF `SectionBody`): a spinner as tall as the content during the first
/// load, InlineRetry if it fails, otherwise the content.
struct SectionBody<T, Content: View>: View {
    let data: T?
    let failed: Bool
    let retry: () -> Void
    let placeholderHeight: CGFloat
    @ViewBuilder let content: (T) -> Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let data {
            content(data)
        } else if failed {
            InlineRetry(retry: retry)
        } else {
            ProgressView().tint(SFTheme.secondaryText(scheme))
                .frame(maxWidth: .infinity).frame(height: placeholderHeight)
                .accessibilityLabel(SFText.t("common.loading"))
        }
    }
}

extension SectionBody where T: Sendable {
    init(query: SourceQuery<T>, placeholderHeight: CGFloat, @ViewBuilder content: @escaping (T) -> Content) {
        self.init(data: query.data, failed: query.failed, retry: { query.retry() }, placeholderHeight: placeholderHeight, content: content)
    }
}

/// Glass settings button at the right of the large title (the place of SF's ProfileButton: the Profile is not ported).
struct SettingsTitleButton: View {
    let ui: MusicUI
    var body: some View {
        GlassCircleButton(symbol: "gearshape", label: SFText.t("nav.settings")) { ui.showSettings = true }
    }
}

/// Horizontal row of artist circles (Radio: "Your Artists", top artists of the charts).
struct ArtistRow: View {
    let artists: [ArtistSummary]
    var size: CGFloat = 76
    let hint: String
    let onPress: (ArtistSummary) -> Void

    var body: some View {
        Carousel(spacing: 14) {
            ForEach(artists, id: \.id) { a in
                Button { onPress(a) } label: { ArtistCircle(artist: a, size: size) }
                    .buttonStyle(PressOpacityStyle(pressed: 0.6))
                    .accessibilityHint(hint)
            }
        }
    }
}
