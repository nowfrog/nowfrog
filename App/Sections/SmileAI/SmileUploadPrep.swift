import SwiftUI
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import CoreTransferable
import NowfrogCore

/// A file picked in Photos or Files, copied where the app may read it.
struct SmilePickedFile: Sendable {
    let url: URL
    let name: String
    /// A copy the app made (deleted once queued); false for a Files URL used in place.
    let temporary: Bool
}

struct SmilePrepared: Sendable {
    let url: URL
    let name: String
    let temporary: Bool
}

/// Photos items as files, keeping the original file name (IMG_1234.MOV).
struct SmileMovieTransfer: Transferable {
    let file: SmilePickedFile

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            SmileMovieTransfer(file: try SmileUploadPrep.copyToTemp(received.file))
        }
    }
}

struct SmileImageTransfer: Transferable {
    let file: SmilePickedFile

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            SmileImageTransfer(file: try SmileUploadPrep.copyToTemp(received.file))
        }
    }
}

/// Makes picked files ready for the server: videos faststart (the index in front, so they play while
/// downloading: the server's own faststart is skipped for big files, dossier bug 12); images the server would not
/// list (HEIC, TIFF…) as JPEG.
enum SmileUploadPrep {
    static var tempRoot: URL { FileManager.default.temporaryDirectory.appendingPathComponent("smileai-picked", isDirectory: true) }

    nonisolated static func copyToTemp(_ source: URL) throws -> SmilePickedFile {
        let dir = tempRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent(source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: target)
        return SmilePickedFile(url: target, name: source.lastPathComponent, temporary: true)
    }

    nonisolated static func stem(_ name: String) -> String {
        let e = SmileNames.ext(name)
        return e.isEmpty ? name : String(name.dropLast(e.count + 1))
    }

    nonisolated static func isVideo(_ url: URL, name: String) -> Bool {
        if SmileNames.kind(name) == .video { return true }
        return UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) ?? false
    }

    nonisolated static func prepare(_ file: SmilePickedFile, for folder: SmileFolder) async -> SmilePrepared? {
        if isVideo(file.url, name: file.name) {
            if let out = await faststart(file.url, name: file.name) { return out }
            return SmilePrepared(url: file.url, name: file.name, temporary: false)
        }
        guard folder == .ai else { return nil }
        if SmileNames.kind(file.name) == .image {
            return SmilePrepared(url: file.url, name: file.name, temporary: false)
        }
        guard let data = try? Data(contentsOf: file.url), let jpeg = jpeg(data) else { return nil }
        let name = stem(file.name) + ".jpg"
        let dir = tempRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(name)
            try jpeg.write(to: url, options: .atomic)
            return SmilePrepared(url: url, name: name, temporary: true)
        } catch {
            return nil
        }
    }

    /// Lossless re-mux with the movie index first (passthrough, no re-encoding). nil = keep the original.
    nonisolated static func faststart(_ url: URL, name: String) async -> SmilePrepared? {
        let asset = AVURLAsset(url: url)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else { return nil }
        session.shouldOptimizeForNetworkUse = true
        let dir = tempRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let mp4Name = stem(name) + ".mp4"
        do {
            let out = dir.appendingPathComponent(mp4Name)
            try await session.export(to: out, as: .mp4)
            return SmilePrepared(url: out, name: mp4Name, temporary: true)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            return nil
        }
    }

    /// JPEG for images the server does not list (HEIC and others); data already in a listed type stays as is.
    nonisolated static func jpeg(_ data: Data) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: 100_000]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    /// For the Shortcuts action: data and name the server will list.
    nonisolated static func listable(_ data: Data, name: String) -> (data: Data, name: String)? {
        if SmileNames.kind(name) != nil { return (data, name) }
        guard let jpeg = jpeg(data) else { return nil }
        return (jpeg, stem(name) + ".jpg")
    }
}

/// SmileAI's look (dossier §8): Netflix-dark, red accent, gold, Shorts purple, the gradient wordmark.
enum SmilePalette {
    /// Follows the system appearance: the SmileAI near-black in Dark Mode, the system colours in Light Mode.
    static let background = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(Color(hex: 0x141414)) : .systemBackground })
    static let card = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(Color(hex: 0x1E1E1E)) : .secondarySystemBackground })
    static let red = Color(hex: 0xE50914)
    static let gold = Color(hex: 0xF5C518)
    static let purple = Color(hex: 0xC471ED)
    static let wordmark = LinearGradient(colors: [Color(hex: 0xE50914), Color(hex: 0xFF6B6B), Color(hex: 0xC471ED), Color(hex: 0x12C2E9)],
                                         startPoint: .leading, endPoint: .trailing)
}
