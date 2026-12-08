import NowfrogCore
import PhotosUI
import SwiftUI
import UIKit

/// Playlist photos (SF `platform/playlistCovers.ts`): square crop, JPEG 0.8, saved as
/// `Documents/covers/playlist-<id>-<ms>.jpg`; the previous file is removed.
enum PlaylistCovers {
    static func save(_ item: PhotosPickerItem, playlist id: Int64, replacing old: String?, library: MusicLibrary) async throws {
        guard let data = try await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let side = min(image.size.width, image.size.height)
        let square = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            image.draw(at: CGPoint(x: (side - image.size.width) / 2, y: (side - image.size.height) / 2))
        }
        guard let jpeg = square.jpegData(compressionQuality: 0.8) else { throw CocoaError(.fileWriteUnknown) }
        let path = "covers/playlist-\(id)-\(Int64(Date().timeIntervalSince1970 * 1000)).jpg"
        let dir = PlaylistCoverFiles.documents.appendingPathComponent("covers", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try jpeg.write(to: PlaylistCoverFiles.documents.appendingPathComponent(path), options: .atomic)
        try await library.setPlaylistCover(id, path)
        if let oldURL = PlaylistCoverFiles.url(old) { try? FileManager.default.removeItem(at: oldURL) }
    }

    static func remove(playlist id: Int64, current: String?, library: MusicLibrary) async throws {
        try await library.setPlaylistCover(id, nil)
        if let url = PlaylistCoverFiles.url(current) { try? FileManager.default.removeItem(at: url) }
    }
}
