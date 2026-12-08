import Foundation

public enum ProfilePhotoError: Error, Equatable, Sendable {
    /// The picked image has no pixels.
    case emptyImage
    /// The renderer did not produce a JPEG.
    case notJPEG
}

/// The owner's profile photo: one JPEG, `Documents/Profile/photo.jpg`, at most `maxSide` pixels on its longest side.
/// It sits next to `profile.json`, so it is visible in Files and goes into the off-phone backup; the profile refers to
/// it by its Documents-relative path. Image decoding and encoding is the app's job (UIKit), handed in as `render`.
public struct ProfilePhotoStore: Sendable {
    public static let maxSide = 1024
    public static let fileName = "photo.jpg"
    /// Path relative to Documents, as stored in `Profile.photo` and used by the backup.
    public static let relativePath = UserFolder.profile.rawValue + "/" + fileName

    public struct Size: Equatable, Sendable {
        public var width: Int
        public var height: Int
        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
    }

    private let folders: LocalFolders

    public init(folders: LocalFolders) {
        self.folders = folders
    }

    public var fileURL: URL { folders.url(.profile).appendingPathComponent(Self.fileName) }

    /// The size to render a `source`-sized image at: unchanged when it fits, else scaled so the longest side is `maxSide`.
    public static func fitted(_ source: Size, maxSide: Int = maxSide) -> Size {
        let longest = max(source.width, source.height)
        guard longest > maxSide else { return source }
        let scale = Double(maxSide) / Double(longest)
        return Size(width: max(1, Int((Double(source.width) * scale).rounded())),
                    height: max(1, Int((Double(source.height) * scale).rounded())))
    }

    /// Renders the photo at the fitted size, replaces the stored JPEG atomically and returns the path for `Profile.photo`.
    /// On any error the previous photo is left as it was.
    @discardableResult
    public func save(sourceSize: Size, render: (Size) throws -> Data) throws -> String {
        guard sourceSize.width > 0, sourceSize.height > 0 else { throw ProfilePhotoError.emptyImage }
        let data = try render(Self.fitted(sourceSize))
        guard data.count >= 4, data[data.startIndex] == 0xFF, data[data.startIndex + 1] == 0xD8 else {
            throw ProfilePhotoError.notJPEG
        }
        try FileManager.default.createDirectory(at: folders.url(.profile), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
        return Self.relativePath
    }

    /// Deletes the stored photo; nothing to do when there is none.
    public func remove() throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try FileManager.default.removeItem(at: fileURL)
    }

    /// The file for a `Profile.photo` path: only JPEGs directly inside `Documents/Profile/` (a restored or hand-edited
    /// profile.json cannot point elsewhere).
    public func url(for relativePath: String?) -> URL? {
        guard let relativePath else { return nil }
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == Substring(UserFolder.profile.rawValue) else { return nil }
        let name = String(parts[1])
        let lower = name.lowercased()
        guard !name.hasPrefix("."), !name.contains("\\"), lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") else { return nil }
        return folders.url(.profile).appendingPathComponent(name)
    }

    /// The JPEG bytes, or nil when the path is invalid or the file is missing.
    public func load(_ relativePath: String?) -> Data? {
        guard let url = url(for: relativePath) else { return nil }
        return try? Data(contentsOf: url)
    }

    /// When the file last changed, so the app can notice a photo replaced by a restore; nil when missing.
    public func modificationDate(_ relativePath: String?) -> Date? {
        guard let url = url(for: relativePath),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return attrs[.modificationDate] as? Date
    }
}
