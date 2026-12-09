import SwiftUI
import NowfrogCore

/// What a tab's single NavigationStack can push: a section, or a group screen that is not in the bar.
enum ShellRoute: Hashable {
    case section(AppSection)
    case group(ShellTab)
    /// One item of a section (Today's rows): its detail, pushed on the current stack.
    case item(ItemRoute)
}

extension View {
    /// Registered once, at the root of each tab's stack: pushed screens never add a stack or a bar of their own.
    func shellDestinations() -> some View {
        navigationDestination(for: ShellRoute.self) { route in
            switch route {
            case .section(let s): SectionScreen(section: s)
            case .group(let g): ShellScreen(tab: g)
            case .item(let r): ItemScreen(route: r)
            }
        }
    }
}

/// A tab of the bar: exactly one NavigationStack, the profile button on its root only.
struct ShellTabRoot: View {
    let tab: ShellTab

    var body: some View {
        NavigationStack {
            ShellScreen(tab: tab)
                .profileToolbar()
                .shellDestinations()
        }
    }
}

/// The content of a tab or of a pushed group, with no NavigationStack of its own.
struct ShellScreen: View {
    let tab: ShellTab

    var body: some View {
        switch tab {
        case .today: TodayView()
        case .library: LibraryView()
        case .diary: DiaryView()
        case .social: SocialView()
        case .life: LifeView()
        case .section(let s): SectionScreen(section: s)
        case .more: MoreView()
        case .search: EmptyView()
        }
    }
}

/// A section at its root. Music is the Spotifrog world (full screen): here it is a launcher.
struct SectionScreen: View {
    let section: AppSection

    var body: some View {
        if section == .music {
            MusicLauncherView()
        } else {
            let entry = SectionRegistry.entry(section)
            entry.destination()
                .navigationTitle(entry.title)
        }
    }
}

/// The Music tab's root: the world opens by itself when the tab is chosen; this brings it back after closing it.
struct MusicLauncherView: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let entry = SectionRegistry.entry(.music)
        ScrollView {
            VStack(spacing: 20) {
                Button {
                    env.openMusic()
                } label: {
                    SectionTile(entry: entry, height: 220)
                }
                .buttonStyle(TilePressStyle())
                .accessibilityLabel("Open Music")

                Button {
                    env.openMusic()
                } label: {
                    Label("Open Music", systemImage: "play.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.glassProminent)
                .accessibilityHidden(true)

                Text("Spotifrog opens full screen. Close it with the arrow at the top to come back here.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Music")
    }
}
