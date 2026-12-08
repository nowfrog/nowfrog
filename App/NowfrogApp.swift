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
            if phase == .active {
                Task { await env.becameActive() }
            }
        }
    }
}
