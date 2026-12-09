import SwiftUI
import LocalAuthentication

/// Shows `content` only after Face ID / passcode. The unlock is shared (`AppEnvironment.diaryUnlocked`), so nested
/// gates and search agree; it locks again when the app goes to the background.
struct BiometricGate<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @Environment(AppEnvironment.self) private var env
    @State private var visible = false
    @State private var message: String?
    @State private var asking = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if env.diaryUnlocked {
                content()
            } else {
                locked
            }
        }
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { env.diaryUnlocked = false }
            if phase == .active, visible, !env.diaryUnlocked { Task { await unlock() } }
        }
    }

    private var locked: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("Diary is locked")
                .font(.title2.bold())
            if let message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button("Unlock") { Task { await unlock() } }
                .buttonStyle(.glassProminent)
                .disabled(asking)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            if scenePhase == .active { await unlock() }
        }
    }

    private func unlock() async {
        guard !asking, !env.diaryUnlocked else { return }
        asking = true
        defer { asking = false }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No passcode on the device: there is nothing to unlock with.
            message = "Set a passcode in Settings to protect your Diary."
            env.diaryUnlocked = true
            return
        }
        do {
            env.diaryUnlocked = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock your Diary.")
            // A real Face ID / passcode success also opens the Journal shown right behind this gate (one prompt, not two).
            if env.diaryUnlocked { env.journal.authenticated() }
            message = nil
        } catch {
            message = error.localizedDescription
        }
    }
}
