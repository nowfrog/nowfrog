import SwiftUI
import NowfrogCore

/// Library and Life: section tiles sized from the visible height. Both groups share ONE tile size and grid (two even
/// columns, an odd last tile spanning the row): the size that makes the shorter group (Life) fill the page, so
/// Library's tiles look exactly like Life's and its extra row scrolls. No NavigationStack: the tab or the pusher owns it.
struct TileGridView: View {
    let title: String
    let tab: RootTab
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .headline) private var minTile: CGFloat = 88
    /// Tiles grow to fill the whole visible page (Andrea: "occupare meglio la pagina intera adattandosi
    /// dinamicamente"); the cap only stops a group with very few tiles from becoming giant slabs.
    @ScaledMetric(relativeTo: .headline) private var maxTile: CGFloat = 260
    /// Shared by both groups (and kept across launches), so a tab measured at a bad moment still gets the right size.
    @AppStorage("shell.tiles.visibleHeight") private var visibleHeight: Double = 0

    private let spacing: CGFloat = 12
    private let topPadding: CGFloat = 4
    private let bottomPadding: CGFloat = 12

    var body: some View {
        let entries = SectionRegistry.entries(in: tab)
        let columns = typeSize.isAccessibilitySize ? 1 : 2
        let rows = stride(from: 0, to: entries.count, by: columns).map { Array(entries[$0..<min($0 + columns, entries.count)]) }
        let height = tileHeight(rows: Self.referenceRows(columns: columns))

        ScrollView {
            VStack(spacing: spacing) {
                ForEach(rows.indices, id: \.self) { i in
                    HStack(spacing: spacing) {
                        ForEach(rows[i]) { entry in
                            tile(entry, height: height)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, topPadding)
            .padding(.bottom, bottomPadding)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: VisibleArea.self) { g in
            VisibleArea(height: g.containerSize.height - g.contentInsets.top - g.contentInsets.bottom,
                        atTop: g.contentOffset.y + g.contentInsets.top < 1)
        } action: { _, area in
            // Measured only at rest at the top, so a collapsing large title cannot feed back into the tile size.
            if area.atTop, area.height > 200, abs(area.height - visibleHeight) >= 1 { visibleHeight = area.height }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(title)
    }

    @ViewBuilder private func tile(_ entry: SectionEntry, height: CGFloat) -> some View {
        if entry.id == .music {
            // Music is the Spotifrog world: full screen, not a pushed page.
            Button { env.openMusic() } label: { SectionTile(entry: entry, height: height) }
                .buttonStyle(TilePressStyle())
                .accessibilityLabel("\(entry.title), \(entry.subtitle)")
        } else {
            NavigationLink(value: ShellRoute.section(entry.id)) { SectionTile(entry: entry, height: height) }
                .buttonStyle(TilePressStyle())
                .accessibilityLabel("\(entry.title), \(entry.subtitle)")
        }
    }

    /// The rows of the tile groups' shorter grid: its tiles fill the page exactly, the other group uses the same size.
    @MainActor static func referenceRows(columns: Int) -> Int {
        let counts = [RootTab.library, .life].map { SectionRegistry.entries(in: $0).count }.filter { $0 > 0 }
        let rows = counts.map { ($0 + columns - 1) / columns }
        return max(rows.min() ?? 1, 1)
    }

    /// Fills the visible height (between the title and the tab bar or mini player) with `rows` rows, within bounds.
    private func tileHeight(rows: Int) -> CGFloat {
        guard rows > 0, visibleHeight > 0 else { return max(minTile, 112) }
        let available = CGFloat(visibleHeight) - topPadding - bottomPadding - CGFloat(rows - 1) * spacing - 2
        return min(max((available / CGFloat(rows)).rounded(.down), minTile), maxTile)
    }

    private struct VisibleArea: Equatable {
        let height: CGFloat
        let atTop: Bool
    }
}

struct LibraryView: View {
    var body: some View { TileGridView(title: "Library", tab: .library) }
}

struct LifeView: View {
    var body: some View { TileGridView(title: "Life", tab: .life) }
}
