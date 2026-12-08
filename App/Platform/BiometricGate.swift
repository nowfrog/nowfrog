import SwiftUI
import LocalAuthentication

/// Shows `content` only after Face ID / passcode. Locks again when the app goes to the background.
struct BiometricGate<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @State private var unlocked = false
    @State private var visible = false
    @State private var message: String?
    @State private var asking = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if unlocked {
                content()
            } else {
                locked
            }
        }
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { unlocked = false }
            if phase == .active, visible, !unlocked { Task { await unlock() } }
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
        guard !asking, !unlocked else { return }
        asking = true
        defer { asking = false }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No passcode on the device: there is nothing to unlock with.
            message = "Set a passcode in Settings to protect your Diary."
            unlocked = true
            return
        }
        do {
            unlocked = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock your Diary.")
            message = nil
        } catch {
            message = error.localizedDescription
        }
    }
}
