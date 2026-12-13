import SwiftUI
import NowfrogCore

/// Library and Life: section tiles sized from the visible height (two even columns, an odd last tile spanning the
/// row). Each group fills the whole page with its own rows (Andrea: Library too, like Life, with no scrolling), down to
/// a minimum tile height. No NavigationStack: the tab or the pusher owns it.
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
    @State private var atTop = true

    private let spacing: CGFloat = 12
    private let topPadding: CGFloat = 4
    private let bottomPadding: CGFloat = 12

    var body: some View {
        let entries = SectionRegistry.entries(in: tab)
        let columns = typeSize.isAccessibilitySize ? 1 : 2
        let rows = stride(from: 0, to: entries.count, by: columns).map { Array(entries[$0..<min($0 + columns, entries.count)]) }
        let height = tileHeight(rows: max(rows.count, 1))

        GeometryReader { proxy in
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
        .onScrollGeometryChange(for: Bool.self) { g in
            g.contentOffset.y + g.contentInsets.top < 1
        } action: { _, top in
            atTop = top
            if top { measure(proxy.size.height) }
        }
        // The page between the large title and the tab bar (the reader sits inside the safe area). Read on the first
        // layout too: onScrollGeometryChange alone only fires on a change, so a page that never scrolled kept a stale
        // height from another moment and its tiles never filled the page.
        .onChange(of: proxy.size.height, initial: true) { _, h in measure(h) }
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

    /// Fills the visible height (between the title and the tab bar or mini player) with `rows` rows, within bounds.
    private func tileHeight(rows: Int) -> CGFloat {
        guard rows > 0, visibleHeight > 0 else { return max(minTile, 112) }
        let available = CGFloat(visibleHeight) - topPadding - bottomPadding - CGFloat(rows - 1) * spacing - 2
        return min(max((available / CGFloat(rows)).rounded(.down), minTile), maxTile)
    }

    /// Measured only at rest at the top, so a collapsing large title cannot feed back into the tile size.
    private func measure(_ h: CGFloat) {
        if atTop, h > 200, abs(h - visibleHeight) >= 1 { visibleHeight = h }
    }
}

struct LibraryView: View {
    var body: some View { TileGridView(title: "Library", tab: .library) }
}

struct LifeView: View {
    var body: some View { TileGridView(title: "Life", tab: .life) }
}
