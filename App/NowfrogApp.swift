import SwiftUI

@main
struct NowfrogApp: App {
    @State private var env = AppEnvironment()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(env)
                .task { await env.start() }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                Task { await env.becameActive() }
            case .background:
                // Lock the Diary whatever screen is showing. Not on .inactive: the Face ID prompt itself makes the app inactive.
                env.diaryUnlocked = false
                env.journal.backgrounded()
            default:
                break
            }
        }
    }
}
