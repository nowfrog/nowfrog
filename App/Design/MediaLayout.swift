import SwiftUI

/// One layout for every cover, poster, photo and screenshot (Movies, TV Shows, Books, Games, Shop): a fixed ratio per
/// media type, the picture filling it and clipped to it, the same outer margin on both sides and the same gap between
/// items. Before this each section sized its pictures from the picture itself (a ZStack around a `scaledToFill` image
/// grows to the image's filled size, wider than its grid cell), so covers overflowed their cells and rows went crooked.
enum MediaAspect {
    /// Posters and covers (films, shows, books, games): width / height.
    static let poster: CGFloat = 2.0 / 3.0
    /// Screenshots and backdrops.
    static let screenshot: CGFloat = 16.0 / 9.0
    /// Photos of things (Shop) and avatars.
    static let square: CGFloat = 1
}

enum MediaLayout {
    /// The outer margin of grids and pages, equal on the leading and trailing side.
    static let margin: CGFloat = 16

    /// The gap between items, the same across a row and between rows (when titles are hidden).
    static func spacing(columns: Int) -> CGFloat { columns >= 3 ? 10 : 14 }
}

/// A box of a fixed ratio (or of exactly the size it is given, with `aspect` nil) that its content fills.
/// The box never takes its size from the content: the content is laid over it, clipped to it, and only the box is
/// hit-tested, so an image of another ratio can neither push its neighbours nor steal their taps.
struct MediaFrame<Content: View>: View {
    var aspect: CGFloat?
    var cornerRadius: CGFloat
    private let content: Content

    init(aspect: CGFloat? = nil, cornerRadius: CGFloat = 8, @ViewBuilder content: () -> Content) {
        self.aspect = aspect
        self.cornerRadius = cornerRadius
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        box
            .overlay { content }
            .clipShape(shape)
            .contentShape(shape)
    }

    @ViewBuilder private var box: some View {
        if let aspect {
            Color.clear.aspectRatio(aspect, contentMode: .fit)
        } else {
            Color.clear
        }
    }
}

/// How many columns a media grid has.
enum MediaColumns: Equatable {
    /// Exactly `n` columns of equal width (the sections' 2 / 3 columns setting).
    case count(Int)
    /// As many columns as fit with at least `minimum` points each, splitting the width evenly.
    case adaptive(minimum: CGFloat)
}

/// A grid of equal columns that split the width evenly, with the same gap between columns and (by default) rows.
/// Items are top-aligned, so covers line up even when one title takes two lines. The caller adds the outer
/// margin (`MediaLayout.margin`) once, on both sides.
struct MediaGrid<Content: View>: View {
    let columns: MediaColumns
    var spacing: CGFloat?
    var rowSpacing: CGFloat?
    private let content: Content

    init(_ columns: MediaColumns, spacing: CGFloat? = nil, rowSpacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.columns = columns
        self.spacing = spacing
        self.rowSpacing = rowSpacing
        self.content = content()
    }

    var body: some View {
        let gap = spacing ?? MediaLayout.spacing(columns: count)
        LazyVGrid(columns: items(gap), alignment: .leading, spacing: rowSpacing ?? gap) {
            content
        }
    }

    private var count: Int {
        switch columns {
        case .count(let n): return max(n, 1)
        case .adaptive: return 3
        }
    }

    private func items(_ gap: CGFloat) -> [GridItem] {
        switch columns {
        case .count(let n):
            return Array(repeating: GridItem(.flexible(), spacing: gap, alignment: .top), count: max(n, 1))
        case .adaptive(let minimum):
            return [GridItem(.adaptive(minimum: minimum), spacing: gap, alignment: .top)]
        }
    }
}

/// The title (and optional second line) under a cover. The title always reserves its two lines, so every card in a
/// row has the same height and the next row starts level.
struct MediaCaption: View {
    let title: String
    var subtitle: String?
    var compact = true
    /// Lines kept for the title (2 lines up cards whose titles wrap; short titles such as a garment type use 1).
    var titleLines = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(compact ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                .lineLimit(titleLines, reservesSpace: true)
                .multilineTextAlignment(.leading)
            if let subtitle {
                Text(subtitle.isEmpty ? " " : subtitle)
                    .font(compact ? .caption2 : .caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
