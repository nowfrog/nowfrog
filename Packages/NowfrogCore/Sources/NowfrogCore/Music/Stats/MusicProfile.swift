import Foundation

/// Spotifrog profile (SF `core/profile.ts`): name (app_state `profile.name`) as stored and shown, its initial, and the
/// profile photo (setting `profile.photo`, relative path, "" = none). Not the app-level nowfrog profile.
public enum MusicProfile {
    /// Characters at most (Unicode scalars, like JS `Array.from`: an emoji counts one).
    public static let nameMax = 40

    /// Name to store: trimmed, at most `nameMax` characters; empty → nil.
    public static func normalizeName(_ raw: String) -> String? { SpotifrogBackup.normalizeProfileName(raw) }

    /// Name to show: the stored one (normalized), otherwise «Tu» / «You».
    public static func displayName(_ stored: String?, translator: SFTranslator) -> String {
        stored.flatMap(normalizeName) ?? translator.t("profile.you")
    }

    /// Initial of the shown name, upper-cased (an emoji stays whole).
    public static func initial(_ stored: String?, translator: SFTranslator) -> String {
        guard let first = displayName(stored, translator: translator).unicodeScalars.first else { return "" }
        return String(first).uppercased()
    }

    /// Profile photo dependencies (picker and files are the app's; here only the logic). `read`/`write` read and write
    /// the `profile.photo` setting.
    public struct PhotoDeps: Sendable {
        /// Opens the picker: the chosen URI, nil if the user cancels.
        public var pick: @Sendable () async throws -> String?
        /// Copies the image into the covers folder and returns the relative path.
        public var store: @Sendable (String) async throws -> String
        public var read: @Sendable () async throws -> String?
        public var write: @Sendable (String) async throws -> Void
        /// Deletes a cover file (errors ignored).
        public var deleteFile: @Sendable (String) -> Void

        public init(pick: @escaping @Sendable () async throws -> String?,
                    store: @escaping @Sendable (String) async throws -> String,
                    read: @escaping @Sendable () async throws -> String?,
                    write: @escaping @Sendable (String) async throws -> Void,
                    deleteFile: @escaping @Sendable (String) -> Void) {
            self.pick = pick; self.store = store; self.read = read; self.write = write; self.deleteFile = deleteFile
        }
    }

    /// Picks a new photo: once the setting is saved the old file is deleted, never the new one. If the write fails the
    /// new file is deleted (no orphans), the old one stays and the error is rethrown. false if the user cancels.
    public static func replacePhoto(_ deps: PhotoDeps) async throws -> Bool {
        guard let source = try await deps.pick() else { return false }
        let old = try await deps.read()
        let path = try await deps.store(source)
        do {
            try await deps.write(path)
        } catch {
            deps.deleteFile(path)
            throw error
        }
        if let old, !old.isEmpty, old != path { deps.deleteFile(old) }
        return true
    }

    /// Removes the photo: first the setting is emptied, then the file is deleted (if the write fails the file stays).
    /// Only `read`, `write` and `deleteFile` are used.
    public static func removePhoto(_ deps: PhotoDeps) async throws {
        let old = try await deps.read()
        try await deps.write("")
        if let old, !old.isEmpty { deps.deleteFile(old) }
    }

    /// URI of the profile photo to show: only if `path` is a photo like the ones the app creates and its file still
    /// exists; otherwise nil and the avatar shows the initial. `exists` and `toUri` are injected.
    public static func photoUri<U>(_ path: String?, exists: (String) -> Bool, toUri: (String) -> U?) -> U? {
        guard let path, SpotifrogBackup.isProfilePhotoPath(path), exists(path) else { return nil }
        return toUri(path)
    }
}
