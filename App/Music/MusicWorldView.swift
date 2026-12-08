import NowfrogCore
import SwiftUI

/// The Spotifrog world, full screen from the Music tile: its own tab bar in Spotifrog's order (Home, Radio, Library,
/// Search), its accent, and the mini player as bottom accessory. Home and Radio arrive in the next phases.
struct MusicWorldView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var tab = 3
    @State private var showPlayer = false

    var body: some View {
        Group {
            if let music = env.music {
                world(music)
            } else if let error = env.musicError {
                ContentUnavailableView("Music", systemImage: "exclamationmark.triangle", description: Text(error))
                    .overlay(alignment: .topLeading) { closeButton.padding() }
            } else {
                ProgressView().task { _ = await env.ensureMusic() }
            }
        }
    }

    private func world(_ music: MusicService) -> some View {
        TabView(selection: $tab) {
            Tab(SFText.t("tabs.home"), systemImage: "house.fill", value: 0) { stack { comingSoon.navigationTitle(SFText.t("tabs.home")) } }
            Tab(SFText.t("tabs.radio"), systemImage: "dot.radiowaves.left.and.right", value: 1) { stack { comingSoon.navigationTitle(SFText.t("tabs.radio")) } }
            Tab(SFText.t("tabs.library"), systemImage: "square.stack.fill", value: 2) {
                stack { LibraryScreen(music: music) }
            }
            Tab(SFText.t("tabs.search"), systemImage: "magnifyingglass", value: 3) { stack { SearchScreen(music: music) } }
        }
        .tint(SFTheme.accent(scheme))
        .tabBarMinimizeBehavior(.onScrollDown)
        .musicAccessory(music) { showPlayer = true }
        .sheet(isPresented: $showPlayer) { NowPlayingScreen(music: music).presentationDragIndicator(.hidden) }
    }

    private func stack<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        NavigationStack {
            content().toolbar { ToolbarItem(placement: .topBarLeading) { closeButton } }
        }
    }

    private var closeButton: some View {
        Button { dismiss() } label: { Image(systemName: "chevron.down") }
            .accessibilityLabel(SFText.t("close"))
    }

    private var comingSoon: some View {
        ContentUnavailableView(SFText.t("soon.title"), systemImage: "music.note", description: Text(SFText.t("soon.message")))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SFTheme.background(scheme))
    }
}

/// Libreria v0: what's in the library (from the imported backup) and the import entry.
struct LibraryScreen: View {
    let music: MusicService
    @State private var snapshot: LibrarySnapshot?
    @State private var recent: [Track] = []

    var body: some View {
        List {
            Section {
                NavigationLink(SFText.t("import.title")) { ImportBackupView(music: music) }
            }
            if let s = snapshot {
                Section {
                    LabeledContent(SFText.t("count.liked"), value: "\(s.liked.count)")
                    LabeledContent(SFText.t("count.playlists"), value: "\(s.playlists.count)")
                    LabeledContent(SFText.t("count.artists"), value: "\(s.followedArtists.count)")
                    LabeledContent(SFText.t("count.albums"), value: "\(s.savedAlbums.count)")
                    LabeledContent(SFText.t("count.plays"), value: "\(s.plays.count)")
                }
            }
            if !recent.isEmpty {
                Section(SFText.italian ? "Ascoltati di recente" : "Recently Played") {
                    ForEach(Array(recent.enumerated()), id: \.offset) { i, t in
                        TrackRow(track: t, playing: music.state.queue.current?.id == t.id)
                            .listRowInsets(EdgeInsets())
                            .onTapGesture {
                                music.play(recent, at: i, context: PlayContext(type: .recent, title: SFText.italian ? "Ascoltati di recente" : "Recently Played"))
                            }
                    }
                }
            }
        }
        .navigationTitle(SFText.t("tabs.library"))
        .task { await reload() }
        .refreshable { await reload() }
    }

    private func reload() async {
        snapshot = try? await music.library.snapshot()
        recent = (try? await music.library.recentTracks(limit: 30)) ?? []
    }
}
