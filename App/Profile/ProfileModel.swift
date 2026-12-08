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
    /// The profile photo, decoded; nil without one (the profile button then shows the initials).
    private(set) var photo: UIImage?
    let store: ProfileStore
    let photos: ProfilePhotoStore
    /// Path and file date of the decoded photo, so it is re-read only when the file changes (e.g. after a restore).
    private var photoStamp: String?

    init(store: ProfileStore) {
        self.store = store
        photos = ProfilePhotoStore(folders: store.folders)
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
        reloadPhoto()
    }

    func save(_ newValue: Profile) throws {
        try store.save(newValue)
        profile = newValue
        reloadPhoto()
    }

    func reloadPhoto() {
        let path = profile?.photo
        let stamp = path.map { "\($0)|\(photos.modificationDate($0)?.timeIntervalSince1970 ?? -1)" }
        guard stamp != photoStamp else { return }
        photoStamp = stamp
        photo = photos.load(path).flatMap { UIImage(data: $0) }
    }

    /// Saves an already cropped photo (downscaled to `ProfilePhotoStore.maxSide`) and points the profile at it.
    func setPhoto(_ image: UIImage) {
        guard profile != nil else { return }
        do {
            let path = try photos.save(sourceSize: ProfilePhotoRender.pixelSize(image)) { size in
                try ProfilePhotoRender.jpeg(image, size: size)
            }
            photoStamp = nil
            update { $0.photo = path }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func removePhoto() {
        do {
            try photos.remove()
            photoStamp = nil
            update { $0.photo = nil }
        } catch {
            lastError = error.localizedDescription
        }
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
        // The photo the restored profile points at (best effort: the profile is usable without it).
        if let photo = profile.profile?.photo, profile.photos.url(for: photo) != nil {
            _ = try? await client.restoreFile(photo, into: folders.documents)
            profile.reloadPhoto()
        }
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
