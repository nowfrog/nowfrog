import AppIntents
import SwiftUI

@main
struct NowfrogApp: App {
    @State private var env: AppEnvironment
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // notifications also show while the app is open (milestones, reminders); before anything schedules one
        AppNotifications.install()
        // image caches are emptied in the background, so iOS does not terminate nowfrog (and its music) for memory
        MemoryTrim.install()
        let env = AppEnvironment()
        _env = State(initialValue: env)
        // Siri, Shortcuts and Spotlight reach the same environment (`@Dependency` in App/Intents).
        AppDependencyManager.shared.add(dependency: env)
    }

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
                Task { await NowfrogSpotlight.refresh(env) }
            case .background:
                // Lock the Diary whatever screen is showing. Not on .inactive: the Face ID prompt itself makes the app inactive.
                env.diaryUnlocked = false
                env.journal.backgrounded()
                env.notes.relock()
                // the share sheet's "which game / note / item?" lists
                ShareCatalogWriter.write(env)
            default:
                break
            }
        }
    }
}
