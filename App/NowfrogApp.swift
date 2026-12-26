import AppIntents
import SwiftUI

@main
struct NowfrogApp: App {
    @UIApplicationDelegateAdaptor(NowfrogAppDelegate.self) private var appDelegate
    @State private var env: AppEnvironment
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // notifications also show while the app is open (milestones, reminders); before anything schedules one
        AppNotifications.install()
        let env = AppEnvironment()
        _env = State(initialValue: env)
        // Siri, Shortcuts and Spotlight reach the same environment (`@Dependency` in App/Intents).
        AppDependencyManager.shared.add(dependency: env)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(env)
                .task {
                    await env.start()
                    // Home and Lock Screen widgets: snapshot of Today in the App Group, reminder check-offs back
                    WidgetPublisher.shared.start(env)
                }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                Task { await env.becameActive() }
                Task { await NowfrogSpotlight.refresh(env) }
                WidgetPublisher.shared.becameActive()
            case .background:
                env.enteredBackground()
                // Lock the Diary whatever screen is showing. Not on .inactive: the Face ID prompt itself makes the app inactive.
                env.diaryUnlocked = false
                env.journal.backgrounded()
                env.notes.relock()
                // the share sheet's "which game / note / item?" lists
                ShareCatalogWriter.write(env)
                WidgetPublisher.shared.enteredBackground()
            default:
                break
            }
        }
        // the widgets' background refresh (`WidgetRefresh`): iOS picks the moment
        .backgroundTask(.appRefresh(WidgetRefresh.taskID)) { [env = self.env] in
            await WidgetRefresh.run(env)
        }
    }
}
