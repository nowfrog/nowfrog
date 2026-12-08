import SwiftUI
import NowfrogCore

/// The owner's profile as the app sees it. `Documents/Profile/profile.json` is the truth: the model re-reads it when the
/// app comes to the foreground and after every backup or restore, so a profile restored later is picked up without asking.
@MainActor @Observable
final class ProfileModel {
    private(set) var profile: Profile?
    /// "Later" on the welcome screen: the first-launch flow stays hidden until the next launch.
    var onboardingPostponed = false
    /// The last read or write problem, shown in Settings › Profile.
    private(set) var lastError: String?
    let store: ProfileStore

    init(store: ProfileStore) {
        self.store = store
        reload()
    }

    var needsOnboarding: Bool { profile == nil && !onboardingPostponed }

    func reload() {
        do {
            let loaded = try store.load()
            if loaded != profile { profile = loaded }
            lastError = nil
        } catch {
            // A corrupt file has been moved aside by JSONFileStore; ask again.
            profile = nil
            lastError = error.localizedDescription
        }
    }

    func save(_ newValue: Profile) throws {
        try store.save(newValue)
        profile = newValue
    }

    /// Saves a change made from Settings, stamping `updatedAt`.
    func update(_ change: (inout Profile) -> Void) {
        guard var p = profile else { return }
        change(&p)
        p.updatedAt = Date()
        do { try save(p) } catch { lastError = error.localizedDescription }
    }

    func showOnboarding() { onboardingPostponed = false }
}

extension AppEnvironment {
    /// First launch after a reinstall: brings back only `Profile/profile.json` from the nowfrog backup (never overwriting
    /// a local file). Returns false when the backup has no profile. The rest of the files are restored from Settings.
    func restoreProfileFromBackup() async throws -> Bool {
        guard let api = await api(for: .nowfrog) else { throw AppError.noServer }
        let client = BackupClient(api: api, documents: folders.documents, monitor: monitor)
        let written = try await client.restoreFile(ProfileStore.relativePath, into: folders.documents)
        profile.reload()
        return written
    }
}

/// Shows the first-launch flow full screen while there is no profile, and keeps the profile in step with the file.
struct ProfileOnboardingModifier: ViewModifier {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: Binding(get: { env.profile.needsOnboarding }, set: { _ in })) {
                OnboardingView()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { env.profile.reload() }
            }
            // A full restore (Settings › Data) or a backup run may have brought profile.json back.
            .onChange(of: env.isBackingUp) { _, busy in
                if !busy { env.profile.reload() }
            }
    }
}

extension View {
    func profileOnboarding() -> some View { modifier(ProfileOnboardingModifier()) }
}
