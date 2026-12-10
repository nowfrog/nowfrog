import NowfrogCore
import SwiftUI

/// The Spotifrog world, full screen from the Music tile: its own tab bar in Spotifrog's order (Home, Radio, Library,
/// Search), each tab a NavigationStack with the shared routes; toasts, the Add to playlist and Settings sheets, the
/// mini player as bottom accessory; the first-launch artist selection over everything, once per session.
struct MusicWorldView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var presentation = PlayerPresentation()
    @State private var onboarding = false
    @State private var fatal = JSHost.fatalErrors.error
    @Namespace private var zoom

    var body: some View {
        Group {
            if let fatal {
                // the YouTube layer could not load (SF fatal error screen); Retry forgets it, as in Spotifrog
                ErrorScreen(details: fatal, onRetry: { JSHost.fatalErrors.clear() })
                    .overlay(alignment: .topLeading) { closeButton.padding() }
            } else if let music = env.music {
                world(music.ui)
            } else if let error = env.musicError {
                MusicStartupError(detail: error) { Task { _ = await env.ensureMusic() } }
                    .overlay(alignment: .topLeading) { closeButton.padding() }
            } else {
                ProgressView().tint(SFTheme.accent(scheme))
                    .accessibilityLabel(SFText.t("errors.startup.loading"))
                    .task { _ = await env.ensureMusic() }
            }
        }
        .modifier(MusicTransitionsProvider(appearance: env.music?.ui.appearance))
        .task {
            for await details in Self.fatalUpdates() { fatal = details }
        }
    }

    /// The fatal error store as a stream of its current value (first value at once).
    private static func fatalUpdates() -> AsyncStream<FatalErrorDetails?> {
        AsyncStream { continuation in
            continuation.yield(JSHost.fatalErrors.error)
            let off = JSHost.fatalErrors.subscribe { continuation.yield(JSHost.fatalErrors.error) }
            continuation.onTermination = { _ in off() }
        }
    }

    private func world(_ ui: MusicUI) -> some View {
        @Bindable var ui = ui
        return TabView(selection: $ui.tab) {
            Tab(SFText.t("tabs.home"), systemImage: "house.fill", value: 0) {
                stack(ui, 0) { HomeScreen(ui: ui) }
            }
            Tab(SFText.t("tabs.radio"), systemImage: "dot.radiowaves.left.and.right", value: 1) {
                stack(ui, 1) { RadioScreen(ui: ui) }
            }
            Tab(SFText.t("tabs.library"), systemImage: "square.stack.fill", value: 2) {
                stack(ui, 2) { LibraryScreen(ui: ui) }
            }
            Tab(SFText.t("tabs.search"), systemImage: "magnifyingglass", value: 3) {
                stack(ui, 3) { SearchScreen(ui: ui) }
            }
        }
        .tint(SFTheme.accent(scheme))
        .environment(\.musicZoom, zoom)
        .environment(\.musicDownloads, ui.downloads)
        .tabBarMinimizeBehavior(.onScrollDown)
        .toolbarColorScheme(ui.darkChrome ? .dark : nil, for: .tabBar)
        .musicAccessory(ui.music, presentation)
        .nowPlayingOverlay(ui, presentation)
        // milestone celebration over the tabs, never over a modal (SF CelebrationOverlay in the root layout)
        .overlay {
            CelebrationOverlay(queue: ui.celebrations,
                               blocked: ui.showSettings || ui.wrapped != nil || ui.addToPlaylist != nil || onboarding || presentation.isOpen,
                               openHistory: { ui.open(.milestones) })
        }
        .toastHost(ui.toast)
        .sheet(item: Binding(get: { ui.addToPlaylist.map(TrackBatch.init) }, set: { ui.addToPlaylist = $0?.tracks })) { batch in
            AddToPlaylistSheet(ui: ui, tracks: batch.tracks)
        }
        .sheet(isPresented: $ui.showSettings, onDismiss: {
            if let launch = ui.wrappedAfterSettings {
                ui.wrappedAfterSettings = nil
                ui.wrapped = launch
            }
        }) { MusicSettingsSheet(ui: ui) }
        .fullScreenCover(item: $ui.wrapped) { launch in
            WrappedScreen(ui: ui, preview: launch.preview)
                .modifier(MusicTransitionsProvider(appearance: ui.appearance))
        }
        .fullScreenCover(isPresented: $onboarding) {
            ArtistOnboardingView(ui: ui) { onboarding = false }
                .modifier(MusicTransitionsProvider(appearance: ui.appearance))
                .interactiveDismissDisabled()
        }
        .task { if await ui.discovery.shouldShowOnboarding() { onboarding = true } }
    }

    private func stack<V: View>(_ ui: MusicUI, _ index: Int, @ViewBuilder _ content: () -> V) -> some View {
        @Bindable var ui = ui
        return NavigationStack(path: $ui.paths[index]) {
            content()
                .toolbar { ToolbarItem(placement: .topBarLeading) { closeButton } }
                .navigationDestination(for: MusicRoute.self) { route in MusicDestination(route: route, ui: ui) }
        }
    }

    private var closeButton: some View {
        Button { dismiss() } label: { Image(systemName: "chevron.down") }
            .accessibilityLabel(SFText.t("common.close"))
    }

}

/// Tracks handed to a sheet (Identifiable wrapper).
struct TrackBatch: Identifiable {
    let tracks: [Track]
    var id: String { tracks.map(\.id).joined(separator: ",") }
}

/// The page for a route (SF shared stack screens).
struct MusicDestination: View {
    let route: MusicRoute
    let ui: MusicUI

    var body: some View {
        page.musicZoomDestination(route)
    }

    @ViewBuilder private var page: some View {
        switch route {
        case .liked: LikedPage(ui: ui)
        case .playlist(let id): PlaylistPage(ui: ui, id: id)
        case .album(let id, let seed): AlbumPage(ui: ui, id: id, seed: seed)
        case .artist(let id, let seed): ArtistPage(ui: ui, id: id, seed: seed)
        case .discography(let artistId, let ref, let title, let artistName):
            DiscographyPage(ui: ui, artistId: artistId, ref: ref, title: title, artistName: artistName)
        case .ytplaylist(let id, let seed): RemotePlaylistPage(ui: ui, id: id, seed: seed)
        case .mix(let id): MixPage(ui: ui, id: id)
        case .mood(let params, let title): MoodPage(ui: ui, params: params, title: title)
        case .profile: ProfileScreen(ui: ui)
        case .stats: StatsScreen(ui: ui)
        case .milestones: MilestonesScreen(ui: ui)
        }
    }
}
