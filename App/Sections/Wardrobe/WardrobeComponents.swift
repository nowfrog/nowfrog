import SwiftUI
import NowfrogCore

/// An item's picture: the cut-out fitted on a soft backdrop, or the photo as taken filling its box.
struct WardrobeItemImage: View {
    let item: WardrobeItem
    var maxPixel = 500
    /// Cut-outs fit inside with this inset; originals always fill.
    var inset: CGFloat = 8
    var backdrop = true
    @Environment(AppEnvironment.self) private var env
    @State private var image: UIImage?

    var body: some View {
        let url = env.wardrobe.photoURL(item)
        let isCutout = item.usesCutout && item.cutoutPhoto != nil
        // A picture already in memory is drawn in the cell's first frame, not after `.task` runs (no blank flash).
        let shown = image ?? url.flatMap { WardrobeImageCache.shared.image($0, maxPixel: maxPixel) }
        ZStack {
            if backdrop { Rectangle().fill(Color(.secondarySystemBackground)) }
            if let image = shown {
                if isCutout {
                    Image(uiImage: image).resizable().scaledToFit().padding(inset)
                } else {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            } else {
                Image(systemName: item.category.symbol)
                    .font(.title2)
                    .foregroundStyle(.tertiary)
            }
        }
        .clipped()
        .task(id: "\(url?.path ?? "")#\(env.wardrobe.photoVersion)") {
            guard let url else { image = nil; return }
            if let hit = WardrobeImageCache.shared.image(url, maxPixel: maxPixel) {
                image = hit
                return
            }
            image = await WardrobeImageCache.shared.load(url, maxPixel: maxPixel)
        }
    }
}

/// A piece on a look canvas: just the picture (cut-outs keep their transparency), no backdrop.
struct WardrobePieceImage: View {
    let item: WardrobeItem
    var maxPixel = 600
    @Environment(AppEnvironment.self) private var env
    @State private var image: UIImage?

    var body: some View {
        let url = env.wardrobe.photoURL(item)
        let shown = image ?? url.flatMap { WardrobeImageCache.shared.image($0, maxPixel: maxPixel) }
        Group {
            if let image = shown {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: item.category.symbol).font(.title).foregroundStyle(.tertiary)
            }
        }
        .task(id: "\(url?.path ?? "")#\(env.wardrobe.photoVersion)") {
            guard let url else { image = nil; return }
            image = await WardrobeImageCache.shared.load(url, maxPixel: maxPixel)
        }
    }
}

/// A look drawn on its square canvas, read-only.
struct LookCanvasView: View {
    let look: WardrobeLook
    var maxPixel = 500
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            ZStack(alignment: .topLeading) {
                ForEach(look.pieces.sorted { $0.z < $1.z }, id: \.itemId) { p in
                    if let item = env.wardrobe.item(p.itemId) {
                        WardrobePieceImage(item: item, maxPixel: maxPixel)
                            .frame(width: CGFloat(p.scale) * side, height: CGFloat(p.scale) * side)
                            .position(x: CGFloat(p.x) * side, y: CGFloat(p.y) * side)
                    }
                }
            }
            .frame(width: side, height: side)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// One item in the closet grid.
struct WardrobeItemCard: View {
    let item: WardrobeItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MediaFrame(aspect: MediaAspect.square, cornerRadius: 12) {
                WardrobeItemImage(item: item)
            }
            .overlay(alignment: .topTrailing) { badges.padding(6) }
            .overlay(alignment: .topLeading) {
                if item.quantity > 1 {
                    Text("×\(item.quantity)")
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.thinMaterial, in: Capsule())
                        .padding(6)
                        .accessibilityLabel("\(item.quantity) pieces")
                }
            }
            .opacity(item.archived ? 0.5 : 1)
            // The type, then brand and colour (never the type twice).
            // "" keeps the line, so cards with and without a brand line up
            MediaCaption(title: item.displayTitle, subtitle: item.displaySubtitle ?? "", titleLines: 1)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var badges: some View {
        HStack(spacing: 4) {
            if item.favorite {
                Image(systemName: "heart.fill")
                    .font(.caption2)
                    .foregroundStyle(.pink)
                    .padding(5)
                    .background(.thinMaterial, in: Circle())
                    .accessibilityLabel("Favourite")
            }
        }
    }
}

/// One look in the looks grid.
struct WardrobeLookCard: View {
    let look: WardrobeLook
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MediaFrame(aspect: MediaAspect.square, cornerRadius: 12) {
                ZStack {
                    Rectangle().fill(Color(.secondarySystemBackground))
                    LookCanvasView(look: look, maxPixel: 300).padding(6)
                }
            }
            .overlay(alignment: .topTrailing) {
                if look.favorite {
                    Image(systemName: "heart.fill")
                        .font(.caption2)
                        .foregroundStyle(.pink)
                        .padding(5)
                        .background(.thinMaterial, in: Circle())
                        .padding(6)
                }
            }
            MediaCaption(title: env.wardrobe.lookName(look), subtitle: subtitle)
        }
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        let n = look.pieces.count
        return n == 1 ? "1 item" : "\(n) items"
    }
}

/// Palette colours as round swatches; several can be chosen.
struct WardrobeColorPicker: View {
    @Binding var selection: [String]
    /// Swatches that need a dark checkmark.
    private static let light: Set<String> = ["white", "beige", "yellow", "light blue", "pink"]
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 8)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(WardrobePalette.colors) { c in
                let on = selection.contains(c.name)
                Button {
                    if on { selection.removeAll { $0 == c.name } } else { selection.append(c.name) }
                } label: {
                    Circle()
                        .fill(c.swatch)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                        .frame(width: 30, height: 30)
                        .overlay {
                            if on {
                                Image(systemName: "checkmark")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(Self.light.contains(c.name) ? Color.black : Color.white)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(c.name)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }
}

/// Small colour dots for an item's colours.
struct WardrobeColorDots: View {
    let colors: [String]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(colors, id: \.self) { name in
                Circle()
                    .fill(WardrobePalette.color(named: name)?.swatch ?? Color.gray)
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                    .frame(width: 12, height: 12)
                    .accessibilityLabel(name)
            }
        }
    }
}

/// Spring / Summer / Autumn / Winter as toggles.
struct SeasonToggles: View {
    @Binding var selection: Set<Season>

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Season.allCases) { s in
                let on = selection.contains(s)
                Button {
                    if on { selection.remove(s) } else { selection.insert(s) }
                } label: {
                    Text(s.title)
                        .font(.subheadline.weight(on ? .semibold : .regular))
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.bordered)
                .tint(on ? .accentColor : .secondary)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

/// Horizontal chips (All, Tops, Bottoms…), only the categories in use.
struct WardrobeCategoryChips: View {
    @Binding var selection: WardrobeCategory?
    let available: [WardrobeCategory]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("All", symbol: "square.grid.2x2", on: selection == nil) { selection = nil }
                ForEach(available) { c in
                    chip(c.title, symbol: c.symbol, on: selection == c) { selection = selection == c ? nil : c }
                }
            }
        }
        .scrollClipDisabled()
    }

    private func chip(_ title: String, symbol: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(on ? .semibold : .regular))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .foregroundStyle(on ? Color(.systemBackground) : Color.primary)
                .background(on ? Color.primary : Color(.secondarySystemBackground), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The toast at the bottom of the Wardrobe screens.
struct WardrobeToast: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let model = env.wardrobe
        if model.toast != nil || model.importing > 0 {
            HStack(spacing: 8) {
                if model.importing > 0 {
                    ProgressView().controlSize(.small)
                    Text("Removing backgrounds… \(model.importing) left").font(.subheadline.weight(.medium))
                } else if let toast = model.toast {
                    Text(toast).font(.subheadline.weight(.medium))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
            .padding(.bottom, 24)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
