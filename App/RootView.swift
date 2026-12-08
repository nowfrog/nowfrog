import SwiftUI
import NowfrogCore

struct RootView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var tab: RootTab = .today

    var body: some View {
        @Bindable var env = env
        TabView(selection: $tab) {
            Tab("Today", systemImage: "house", value: RootTab.today) { TodayView() }
            Tab("Library", systemImage: "square.grid.2x2", value: RootTab.library) { LibraryView() }
            Tab("Diary", systemImage: "lock", value: RootTab.diary) { DiaryView() }
            Tab("Social", systemImage: "megaphone", value: RootTab.social) { SocialView() }
            Tab("Life", systemImage: "clock", value: RootTab.life) { LifeView() }
            Tab(value: RootTab.search, role: .search) { SearchView() }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .musicAccessory(env.music) { env.showMusic = true }
        .sheet(isPresented: $env.showSettings) { SettingsView() }
        .fullScreenCover(isPresented: $env.showMusic) { MusicWorldView() }
    }
}
