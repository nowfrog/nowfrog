import NowfrogCore
import PhotosUI
import SwiftUI
import UIKit

/// The Spotifrog profile's name and photo (SF `useProfileName` + `state/profilePhoto.ts`), shared by the profile
/// circles next to the large titles and the Profile page. Reread after every library change. The photo file lives in
/// `Documents/Music/covers/profile-<ms>.jpg` (setting `profile.photo` = `covers/profile-<ms>.jpg`), so it travels with
/// the nowfrog R2 backup together with library.json.
@MainActor
@Observable
final class MusicProfileStore {
    /// Stored name (nil if missing or empty).
    private(set) var name: String?
    /// The photo, only if the setting is a valid profile photo path and its file exists.
    private(set) var photo: UIImage?
    /// False until name and photo have been read once (the circle stays empty: no «T» turning into another letter).
    private(set) var loaded = false

    @ObservationIgnored private let library: MusicLibrary
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private var photoPath: String?
    @ObservationIgnored private var watch: Task<Void, Never>?

    init(library: MusicLibrary, directory: URL) {
        self.library = library
        self.directory = directory
        watch = Task { [weak self] in
            guard let stream = await self?.library.changes() else { return }
            for await _ in stream {
                guard let self else { return }
                await self.reload()
            }
        }
    }

    nonisolated static let nameKey = "profile.name"
    nonisolated static let photoKey = "profile.photo"

    var displayName: String { MusicProfile.displayName(name, translator: SFText.translator) }
    /// Initial of the shown name; "" until loaded.
    var initial: String { loaded ? MusicProfile.initial(name, translator: SFText.translator) : "" }

    func reload() async {
        let storedName = (try? await library.setting(Self.nameKey)) ?? nil
        let storedPhoto = (try? await library.setting(Self.photoKey)) ?? nil
        name = storedName.flatMap(MusicProfile.normalizeName)
        let dir = directory
        let path: String? = MusicProfile.photoUri(storedPhoto,
                                                  exists: { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path) },
                                                  toUri: { $0 })
        if path != photoPath || (path != nil && photo == nil) {
            photoPath = path
            if let path {
                photo = await Self.decode(dir.appendingPathComponent(path))
            } else {
                photo = nil
            }
        }
        loaded = true
    }

    /// Saves the name normalized (spaces, 40 characters); empty is saved as "" and counts as missing («You»).
    func save(name raw: String) async throws {
        try await library.setSetting(Self.nameKey, MusicProfile.normalizeName(raw) ?? "")
    }

    /// Replaces the photo with the picked item (square JPEG like the playlist photos); the old file is deleted.
    func choose(_ item: PhotosPickerItem) async throws {
        let data = try await item.loadTransferable(type: Data.self)
        guard let data else { return }
        _ = try await MusicProfile.replacePhoto(deps(source: data))
        photoPath = nil
        await reload()
    }

    func removePhoto() async throws {
        try await MusicProfile.removePhoto(deps(source: nil))
        photoPath = nil
        photo = nil
        await reload()
    }

    private func deps(source: Data?) -> MusicProfile.PhotoDeps {
        let library = self.library, dir = directory
        return MusicProfile.PhotoDeps(
            pick: { source == nil ? nil : "picked" },
            store: { _ in
                guard let source else { throw CocoaError(.fileReadCorruptFile) }
                return try await Self.store(source, in: dir)
            },
            read: { try await library.setting(Self.photoKey) },
            write: { try await library.setSetting(Self.photoKey, $0) },
            deleteFile: { path in
                guard SpotifrogBackup.isProfilePhotoPath(path) else { return }
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(path))
            })
    }

    /// Square JPEG 0.8 (at most 1024 px) as `covers/profile-<ms>.jpg` under `directory`; returns the relative path.
    nonisolated private static func store(_ data: Data, in dir: URL) async throws -> String {
        let jpeg = try await Task.detached(priority: .userInitiated) { try PlaylistCovers.squareJPEG(data) }.value
        let path = "covers/profile-\(Int64(Date().timeIntervalSince1970 * 1000)).jpg"
        let covers = dir.appendingPathComponent("covers", isDirectory: true)
        try FileManager.default.createDirectory(at: covers, withIntermediateDirectories: true)
        try jpeg.write(to: dir.appendingPathComponent(path), options: .atomic)
        return path
    }

    nonisolated private static func decode(_ url: URL) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return UIImage(data: data)
        }.value
    }
}

/// The photo the Spotifrog profile circles show (title button and Profile header): nowfrog's own profile photo when
/// there is one, else the Spotifrog profile photo; nil = the initial (SF look). The one place deciding it.
@MainActor
enum MusicProfilePhoto {
    static func shown(_ env: AppEnvironment, _ profile: MusicProfileStore) -> UIImage? {
        env.profile.photo ?? profile.photo
    }
}

/// Profile circle next to the large titles (SF `ProfileButton.tsx`): 40 pt glass circle with the profile photo
/// (`MusicProfilePhoto`) or the initial of the name («Y» of «You» if missing); opens the Profile inside the tab.
struct ProfileTitleButton: View {
    let ui: MusicUI
    @Environment(AppEnvironment.self) private var env
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let profile = ui.profile
        Button { ui.open(.profile) } label: { label(profile) }
            .buttonStyle(PressOpacityStyle())
            .musicGlass(in: Circle())
            .accessibilityLabel(SFText.t("profile.open"))
    }

    @ViewBuilder private func label(_ profile: MusicProfileStore) -> some View {
        Group {
            if let photo = MusicProfilePhoto.shown(env, profile) {
                ProfileAvatar(size: 40, initial: profile.initial, photo: photo)
            } else {
                Text(profile.initial)
                    .font(.sf(17, weight: .bold))
                    .lineLimit(1)
                    .foregroundStyle(SFTheme.text(scheme))
            }
        }
        .frame(width: 40, height: 40)
        .contentShape(Circle())
    }
}
