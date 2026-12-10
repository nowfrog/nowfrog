import SwiftUI
import NowfrogCore

/// The bottom bar: up to three tabs chosen by the owner, then our own More and Search. Five tabs at most, so iOS never
/// adds its system "More" (whose navigation bar doubled the back button over a tab's own stack).
struct RootView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var presentation = PlayerPresentation()

    var body: some View {
        @Bindable var env = env
        @Bindable var shell = env.shell
        TabView(selection: $shell.selection) {
            ForEach(shell.tabs, id: \.self) { tab in
                Tab(tab.title, systemImage: tab.symbol, value: tab) {
                    ShellTabRoot(tab: tab)
                }
            }
            Tab("More", systemImage: "ellipsis", value: ShellTab.more) {
                ShellTabRoot(tab: .more)
            }
            Tab(value: ShellTab.search, role: .search) { SearchView() }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tint(shell.accent)
        .musicAccessory(env.music, presentation)
        .nowPlayingOverlay(env.music?.ui, presentation) { env.showMusic = true }
        .modifier(MusicTransitionsProvider(appearance: env.music?.ui.appearance))
        .sheet(isPresented: $env.showSettings) { SettingsView().tint(shell.accent) }
        .fullScreenCover(isPresented: $env.showMusic) { MusicWorldView() }
        .profileOnboarding()
        .voiceMemoRecorder()
        .intentRoutes()
        .financeIncomePrompt()
        .shareIntakeBanner()
        .modifier(ShellPreferencesSync())
        // A Music tab has no screen of its own: choosing it (or launching on it) opens the Spotifrog world.
        .onChange(of: shell.selection) { _, tab in
            if tab == .section(.music) { env.openMusic() }
        }
        .task {
            if shell.selection == .section(.music) { env.openMusic() }
        }
    }
}
