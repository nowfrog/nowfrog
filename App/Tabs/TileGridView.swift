import SwiftUI
import NowfrogCore

/// Library and Life: section tiles sized from the visible height so a whole group fits without scrolling
/// (scrolling only as a fallback, e.g. with large Dynamic Type). No NavigationStack: the tab or the pusher owns it.
struct TileGridView: View {
    let title: String
    let tab: RootTab
    /// Groups not in the bar, offered under the tiles (Library only).
    var showsMore = false

    @Environment(AppEnvironment.self) private var env
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .headline) private var minTile: CGFloat = 88
    @State private var visibleHeight: CGFloat = 0
    @State private var moreHeight: CGFloat = 0

    private let spacing: CGFloat = 12
    private let topPadding: CGFloat = 4
    private let bottomPadding: CGFloat = 12
    private let moreGap: CGFloat = 22

    var body: some View {
        let entries = SectionRegistry.entries(in: tab)
        let columns = typeSize.isAccessibilitySize ? 1 : 2
        let rows = stride(from: 0, to: entries.count, by: columns).map { Array(entries[$0..<min($0 + columns, entries.count)]) }
        let height = tileHeight(rows: rows.count)
        let hidden = showsMore ? env.shell.preferences.hiddenGroups.filter { $0 != .library } : []

        ScrollView {
            VStack(alignment: .leading, spacing: moreGap) {
                VStack(spacing: spacing) {
                    ForEach(rows.indices, id: \.self) { i in
                        HStack(spacing: spacing) {
                            ForEach(rows[i]) { entry in
                                tile(entry, height: height)
                            }
                        }
                    }
                }
                if !hidden.isEmpty {
                    MoreGroupsStrip(groups: hidden)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { moreHeight = $0 }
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
            if area.atTop, area.height > 200 { visibleHeight = area.height }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(title)
        .onChange(of: hidden.isEmpty) { _, empty in if empty { moreHeight = 0 } }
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

    /// Fills the visible height (between the title and the tab bar or mini player), within sensible bounds.
    private func tileHeight(rows: Int) -> CGFloat {
        guard rows > 0, visibleHeight > 0 else { return max(minTile, 112) }
        let more = moreHeight > 0 ? moreHeight + moreGap : 0
        let available = visibleHeight - topPadding - bottomPadding - more - CGFloat(rows - 1) * spacing - 2
        return min(max((available / CGFloat(rows)).rounded(.down), minTile), 172)
    }

    private struct VisibleArea: Equatable {
        let height: CGFloat
        let atTop: Bool
    }
}

/// Library › More: the group screens that are not in the tab bar, as glass buttons.
struct MoreGroupsStrip: View {
    let groups: [ShellTab]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("More")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(groups, id: \.self) { group in
                            NavigationLink(value: ShellRoute.group(group)) {
                                Label(group.title, systemImage: group.symbol)
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 4)
                            }
                            .buttonStyle(.glass)
                        }
                    }
                }
            }
            .scrollClipDisabled()
        }
    }
}

struct LibraryView: View {
    var body: some View { TileGridView(title: "Library", tab: .library, showsMore: true) }
}

struct LifeView: View {
    var body: some View { TileGridView(title: "Life", tab: .life) }
}
