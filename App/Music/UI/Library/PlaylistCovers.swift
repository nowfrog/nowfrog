import ImageIO
import NowfrogCore
import PhotosUI
import SwiftUI
import UIKit

/// Playlist photos (SF `platform/playlistCovers.ts`): square crop, JPEG 0.8, saved as
/// `Documents/covers/playlist-<id>-<ms>.jpg`; the previous file is removed. Decoded with ImageIO off the main thread
/// and saved at scale 1, at most 1024 px a side.
enum PlaylistCovers {
    static func save(_ item: PhotosPickerItem, playlist id: Int64, replacing old: String?, library: MusicLibrary) async throws {
        guard let data = try await item.loadTransferable(type: Data.self) else { throw CocoaError(.fileReadCorruptFile) }
        try await save(data, playlist: id, replacing: old, library: library)
    }

    /// A photo's bytes (Choose Photo, or a photo Claude sent with `music.playlist_cover`) as the playlist's cover.
    static func save(_ data: Data, playlist id: Int64, replacing old: String?, library: MusicLibrary) async throws {
        let jpeg = try await Task.detached(priority: .userInitiated) { try squareJPEG(data) }.value
        let path = "covers/playlist-\(id)-\(Int64(Date().timeIntervalSince1970 * 1000)).jpg"
        let dir = PlaylistCoverFiles.documents.appendingPathComponent("covers", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try jpeg.write(to: PlaylistCoverFiles.documents.appendingPathComponent(path), options: .atomic)
        try await library.setPlaylistCover(id, path)
        if let oldURL = PlaylistCoverFiles.url(old) { try? FileManager.default.removeItem(at: oldURL) }
    }

    nonisolated static func squareJPEG(_ data: Data) throws -> Data {
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithData(data as CFData, opts) else { throw CocoaError(.fileReadCorruptFile) }
        // long side large enough for a 1024 px short side once cropped
        let thumbOpts = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                         kCGImageSourceThumbnailMaxPixelSize: PlaylistCoverSize.maxSide * 2] as CFDictionary
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts) else { throw CocoaError(.fileReadCorruptFile) }
        let w = Double(cg.width), h = Double(cg.height)
        let side = CGFloat(PlaylistCoverSize.pixelSide(width: w, height: h))
        let scale = side / CGFloat(min(w, h))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let square = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            let dw = CGFloat(w) * scale, dh = CGFloat(h) * scale
            UIImage(cgImage: cg).draw(in: CGRect(x: (side - dw) / 2, y: (side - dh) / 2, width: dw, height: dh))
        }
        guard let jpeg = square.jpegData(compressionQuality: 0.8) else { throw CocoaError(.fileWriteUnknown) }
        return jpeg
    }

    static func remove(playlist id: Int64, current: String?, library: MusicLibrary) async throws {
        try await library.setPlaylistCover(id, nil)
        if let url = PlaylistCoverFiles.url(current) { try? FileManager.default.removeItem(at: url) }
    }
}

/// Thumbnails of playlist photos at the size they are drawn, decoded off the main thread and cached by path.
@MainActor
enum CoverThumbnails {
    private static let cache = NSCache<NSString, UIImage>()

    static func pixels(_ points: CGFloat) -> Int { [180, 360, 544, 1200].first { CGFloat($0) >= points * 3 } ?? 1200 }
    private static func key(_ url: URL, _ px: Int) -> NSString { "\(url.path)@\(px)" as NSString }

    static func cached(_ url: URL, points: CGFloat) -> UIImage? { cache.object(forKey: key(url, pixels(points))) }

    static func load(_ url: URL, points: CGFloat) async -> UIImage? {
        let px = pixels(points)
        if let hit = cache.object(forKey: key(url, px)) { return hit }
        let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let o = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                     kCGImageSourceThumbnailMaxPixelSize: px] as CFDictionary
            return CGImageSourceCreateThumbnailAtIndex(src, 0, o).map { UIImage(cgImage: $0) }
        }.value
        if let image { cache.setObject(image, forKey: key(url, px)) }
        return image
    }
}
