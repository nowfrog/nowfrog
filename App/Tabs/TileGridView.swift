import SwiftUI
import NowfrogCore

/// Library and Life: a two-column grid of gradient tiles, each opening its section.
struct TileGridView: View {
    let title: String
    let tab: RootTab
    var tileHeight: CGFloat = 150
    @Environment(AppEnvironment.self) private var env

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(SectionRegistry.entries(in: tab)) { entry in
                        if entry.id == .music {
                            // Music is the Spotifrog world: full screen, not a pushed page
                            Button { env.openMusic() } label: {
                                GradientTile(title: entry.title, subtitle: entry.subtitle, colors: entry.tint, height: tileHeight)
                            }
                            .buttonStyle(.plain)
                        } else {
                            NavigationLink(value: entry.id) {
                                GradientTile(title: entry.title, subtitle: entry.subtitle, colors: entry.tint, height: tileHeight)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(title)
            .navigationDestination(for: AppSection.self) { section in
                SectionRegistry.entry(section).destination()
                    .navigationTitle(SectionRegistry.entry(section).title)
            }
            .profileToolbar()
        }
    }
}

struct LibraryView: View {
    var body: some View { TileGridView(title: "Library", tab: .library) }
}

struct LifeView: View {
    var body: some View { TileGridView(title: "Life", tab: .life, tileHeight: 110) }
}
